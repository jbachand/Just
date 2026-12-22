/// Navigation timing milestones supplied by the document loader.
public nonisolated enum JustNavigationTimingPhase: String, CaseIterable, Sendable {
    case unloadEventStart, unloadEventEnd, redirectStart, redirectEnd
    case fetchStart, domainLookupStart, domainLookupEnd, connectStart, connectEnd, secureConnectionStart
    case requestStart, responseStart, responseEnd, domLoading, domInteractive
    case domContentLoadedEventStart, domContentLoadedEventEnd, domComplete, loadEventStart, loadEventEnd
}

/// The kind of document navigation recorded by the host.
public nonisolated enum JustNavigationTimingType: String, Sendable {
    case navigate, reload
    case backForward = "back_forward"
}

/// A snapshot of one document's network and load milestones. Times are relative to navigation start.
/// The loader omits unobserved milestones and any previous-document timings blocked by origin policy.
public nonisolated struct JustNavigationTimingSnapshot: Sendable {
    public var name: String
    public var type: JustNavigationTimingType
    public var nextHopProtocol: String
    public var redirectCount: UInt16
    public var transferSize: UInt64
    public var encodedBodySize: UInt64
    public var decodedBodySize: UInt64
    public var milestones: [JustNavigationTimingPhase: Double]

    public init(name: String, type: JustNavigationTimingType = .navigate, nextHopProtocol: String = "",
                redirectCount: UInt16 = 0, transferSize: UInt64 = 0, encodedBodySize: UInt64 = 0,
                decodedBodySize: UInt64 = 0, milestones: [JustNavigationTimingPhase: Double] = [:]) {
        self.name = name
        self.type = type
        self.nextHopProtocol = nextHopProtocol
        self.redirectCount = redirectCount
        self.transferSize = transferSize
        self.encodedBodySize = encodedBodySize
        self.decodedBodySize = decodedBodySize
        self.milestones = milestones
    }

    func milliseconds(_ phase: JustNavigationTimingPhase) -> Double? {
        if (phase == .redirectStart || phase == .redirectEnd) && redirectCount == 0 { return nil }
        guard let value = milestones[phase], value.isFinite, value >= 0 else { return nil }
        return value
    }
}

nonisolated struct JustLegacyNavigationTiming {
    let navigationStart: Double
    let epochMilliseconds: (JustNavigationTimingPhase) -> Double?
    var snapshot: (() -> JustNavigationTimingSnapshot)? = nil
    var didFinish = false
}

nonisolated extension JustContext {
    /// Attach the actual document navigation start and a reader for its observed milestones.
    /// Values are Unix-epoch milliseconds. Return nil for a phase that has not occurred or is unavailable.
    public func configureNavigationTiming(start: Double, epochMilliseconds: @escaping (JustNavigationTimingPhase) -> Double?) {
        live()
        timeOrigin = start
        justHostState(realm).navigationTiming = JustLegacyNavigationTiming(navigationStart: start, epochMilliseconds: epochMilliseconds)
    }

    /// Configure the document entry before its scripts run. The reader provides current milestones throughout load.
    public func configureNavigationTiming(start: Double, snapshot: @escaping () -> JustNavigationTimingSnapshot) {
        live()
        guard start.isFinite, let raw = realm.pointee.idl,
              !raw.assumingMemoryBound(to: JustIDLRealmCache.self).pointee.workerScope else { return }
        let state = justHostState(realm)
        guard state.navigationTiming?.snapshot == nil else { return }
        timeOrigin = start
        state.navigationTiming = JustLegacyNavigationTiming(navigationStart: start, epochMilliseconds: { phase in
            snapshot().milliseconds(phase).map { start + $0 }
        }, snapshot: snapshot)
    }

    /// Queue the document navigation once, after the host has recorded loadEventEnd.
    public func navigationTimingDidFinish() {
        withRealm { justPerfFinishNavigation(h, realm) }
    }
}

nonisolated func justImpl_Performance_get_timing(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    guard let realm = h.pointee.realms[Int(o.pointee.realm)] else { return .undefined }
    let previous = h.pointee.realm
    if previous != realm { justEnterRealm(h, realm) }
    defer { if previous != realm { justEnterRealm(h, previous) } }
    guard let id = justIDLInterfaceId(h, "PerformanceTiming") else { return .undefined }
    return justIDLNewWrapper(h, id, payload: nil)
}

private nonisolated func justLegacyTiming(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>,
                                          _ phase: JustNavigationTimingPhase? = nil) -> UInt64 {
    guard let realm = h.pointee.realms[Int(o.pointee.realm)],
          let timing = justHostStateIfAny(realm)?.navigationTiming else { return 0 }
    let time = phase.map { timing.epochMilliseconds($0) ?? 0 } ?? timing.navigationStart
    return UInt64(exactly: time.rounded(.down)) ?? 0
}

nonisolated func justImpl_PerformanceTiming_get_navigationStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o)
}
nonisolated func justImpl_PerformanceTiming_get_unloadEventStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .unloadEventStart)
}
nonisolated func justImpl_PerformanceTiming_get_unloadEventEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .unloadEventEnd)
}
nonisolated func justImpl_PerformanceTiming_get_redirectStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .redirectStart)
}
nonisolated func justImpl_PerformanceTiming_get_redirectEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .redirectEnd)
}
nonisolated func justImpl_PerformanceTiming_get_fetchStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .fetchStart)
}
nonisolated func justImpl_PerformanceTiming_get_domainLookupStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .domainLookupStart)
}
nonisolated func justImpl_PerformanceTiming_get_domainLookupEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .domainLookupEnd)
}
nonisolated func justImpl_PerformanceTiming_get_connectStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .connectStart)
}
nonisolated func justImpl_PerformanceTiming_get_connectEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .connectEnd)
}
nonisolated func justImpl_PerformanceTiming_get_secureConnectionStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .secureConnectionStart)
}
nonisolated func justImpl_PerformanceTiming_get_requestStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .requestStart)
}
nonisolated func justImpl_PerformanceTiming_get_responseStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .responseStart)
}
nonisolated func justImpl_PerformanceTiming_get_responseEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .responseEnd)
}
nonisolated func justImpl_PerformanceTiming_get_domLoading(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .domLoading)
}
nonisolated func justImpl_PerformanceTiming_get_domInteractive(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .domInteractive)
}
nonisolated func justImpl_PerformanceTiming_get_domContentLoadedEventStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .domContentLoadedEventStart)
}
nonisolated func justImpl_PerformanceTiming_get_domContentLoadedEventEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .domContentLoadedEventEnd)
}
nonisolated func justImpl_PerformanceTiming_get_domComplete(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .domComplete)
}
nonisolated func justImpl_PerformanceTiming_get_loadEventStart(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .loadEventStart)
}
nonisolated func justImpl_PerformanceTiming_get_loadEventEnd(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt64 {
    justLegacyTiming(h, o, .loadEventEnd)
}

nonisolated func justImpl_PerformanceTiming_toJSON(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let result = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    _ = justDefineValue(h, result.objPtr, justStaticAtom(h, "navigationStart"), justNumber(Double(justLegacyTiming(h, o))), flags: JP.cwe)
    for phase in JustNavigationTimingPhase.allCases {
        _ = justDefineValue(h, result.objPtr, justAtom(h, phase.rawValue), justNumber(Double(justLegacyTiming(h, o, phase))), flags: JP.cwe)
    }
    return result
}
