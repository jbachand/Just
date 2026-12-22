// Modern Navigation Timing. The host currently supplies the document request only.
private nonisolated let justResourceTimingPhases: [JustNavigationTimingPhase] = [
    .redirectStart, .redirectEnd, .fetchStart, .domainLookupStart, .domainLookupEnd, .connectStart, .connectEnd,
    .secureConnectionStart, .requestStart, .responseStart, .responseEnd,
]

private nonisolated let justDocumentTimingPhases: [JustNavigationTimingPhase] = [
    .unloadEventStart, .unloadEventEnd, .domInteractive, .domContentLoadedEventStart, .domContentLoadedEventEnd,
    .domComplete, .loadEventStart, .loadEventEnd,
]

private nonisolated func justTimingSnapshot(_ object: UnsafeMutablePointer<JustObject>) -> JustNavigationTimingSnapshot? {
    justPerfEntryOf(.obj(object)).navigation?()
}

private nonisolated func justTimingMilliseconds(_ object: UnsafeMutablePointer<JustObject>, _ phase: JustNavigationTimingPhase) -> Double {
    justTimingSnapshot(object)?.milliseconds(phase) ?? 0
}

nonisolated func justImpl_PerformanceResourceTiming_get_initiatorType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewStringASCII(h, "navigation")
}

nonisolated func justImpl_PerformanceResourceTiming_get_nextHopProtocol(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, justTimingSnapshot(o)?.nextHopProtocol ?? "")
}

nonisolated func justImpl_PerformanceResourceTiming_get_workerStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    0
}

nonisolated func justImpl_PerformanceResourceTiming_get_transferSize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justTimingSnapshot(o)?.transferSize ?? 0
}

nonisolated func justImpl_PerformanceResourceTiming_get_encodedBodySize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justTimingSnapshot(o)?.encodedBodySize ?? 0
}

nonisolated func justImpl_PerformanceResourceTiming_get_decodedBodySize(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justTimingSnapshot(o)?.decodedBodySize ?? 0
}

nonisolated func justImpl_PerformanceResourceTiming_get_serverTiming(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let result = justNewArray(h, capacity: 0)
    if result.isException { return result }
    if justSetIntegrity(h, result.objPtr, .frozen) < 0 {
        justFree(h, result)
        return .exception
    }
    return result
}

nonisolated func justImpl_PerformanceNavigationTiming_get_type(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewString(h, (justTimingSnapshot(o)?.type ?? .navigate).rawValue)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_redirectCount(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 {
    justTimingSnapshot(o)?.redirectCount ?? 0
}

nonisolated func justImpl_PerformanceResourceTiming_toJSON(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justTimingJSON(h, o, includeDocument: false)
}

nonisolated func justImpl_PerformanceNavigationTiming_toJSON(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justTimingJSON(h, o, includeDocument: true)
}

private nonisolated func justTimingJSON(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, includeDocument: Bool) -> JustValue {
    let entry = justPerfEntryOf(.obj(o))
    guard let snapshot = entry.navigation?() else { return justPerfEntryJSON(h, entry, duration: entry.duration) }
    let json = justPerfEntryJSON(h, entry, duration: snapshot.milliseconds(.loadEventEnd) ?? 0)
    if json.isException { return json }
    func put(_ name: String, _ value: JustValue) {
        _ = justDefineValue(h, json.objPtr, justAtom(h, name), value, flags: JP.cwe)
    }
    put("initiatorType", justNewStringASCII(h, "navigation"))
    put("nextHopProtocol", justNewString(h, snapshot.nextHopProtocol))
    put("workerStart", justNumber(0))
    for phase in justResourceTimingPhases { put(phase.rawValue, justNumber(snapshot.milliseconds(phase) ?? 0)) }
    put("transferSize", justNumber(Double(snapshot.transferSize)))
    put("encodedBodySize", justNumber(Double(snapshot.encodedBodySize)))
    put("decodedBodySize", justNumber(Double(snapshot.decodedBodySize)))
    put("serverTiming", justNewArray(h, capacity: 0))
    if includeDocument {
        for phase in justDocumentTimingPhases { put(phase.rawValue, justNumber(snapshot.milliseconds(phase) ?? 0)) }
        put("type", justNewString(h, snapshot.type.rawValue))
        put("redirectCount", justNumber(Double(snapshot.redirectCount)))
    }
    return json
}

nonisolated func justImpl_PerformanceResourceTiming_get_redirectStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .redirectStart)
}

nonisolated func justImpl_PerformanceResourceTiming_get_redirectEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .redirectEnd)
}

nonisolated func justImpl_PerformanceResourceTiming_get_fetchStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .fetchStart)
}

nonisolated func justImpl_PerformanceResourceTiming_get_domainLookupStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .domainLookupStart)
}

nonisolated func justImpl_PerformanceResourceTiming_get_domainLookupEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .domainLookupEnd)
}

nonisolated func justImpl_PerformanceResourceTiming_get_connectStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .connectStart)
}

nonisolated func justImpl_PerformanceResourceTiming_get_connectEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .connectEnd)
}

nonisolated func justImpl_PerformanceResourceTiming_get_secureConnectionStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .secureConnectionStart)
}

nonisolated func justImpl_PerformanceResourceTiming_get_requestStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .requestStart)
}

nonisolated func justImpl_PerformanceResourceTiming_get_responseStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .responseStart)
}

nonisolated func justImpl_PerformanceResourceTiming_get_responseEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .responseEnd)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_unloadEventStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .unloadEventStart)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_unloadEventEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .unloadEventEnd)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_domInteractive(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .domInteractive)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_domContentLoadedEventStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .domContentLoadedEventStart)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_domContentLoadedEventEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .domContentLoadedEventEnd)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_domComplete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .domComplete)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_loadEventStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .loadEventStart)
}

nonisolated func justImpl_PerformanceNavigationTiming_get_loadEventEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double {
    justTimingMilliseconds(o, .loadEventEnd)
}
