// DOM/MediaElement.swift — BRG-18: the HTML media element state machine (HTML §4.8.11), host-independent.
//
// Ported from the app's `MediaElementController` (renderengine/Renderer/MediaElementView.swift: networkState /
// readyState / paused / seeking, the load / resource-selection / resource-fetch algorithms, play / pause / seek, WebKit
// iOS's event order) with AVFoundation replaced by `JustMediaHost`, and from JeffJS's `JeffJSVideoBridge` (the
// provider surface: play / pause / seek / volume / muted / rate / readiness / size). No JS here: the bindings
// (DOM/HTMLMediaElement+Host.swift) read this object and turn its queued tasks into trusted events.
//
// Two directions:
//  * Just -> host (`JustMediaHost`, implemented by the app over AVPlayer, or by a test's fake): load metadata, start
//    the player, apply the rate, seek, volume, release. Every method has a no-op default: with no host the element is
//    inert past `loadstart` (as JeffJS's bridge without a provider).
//  * host -> Just (`host*` methods on `JustMediaElement`): metadata arrived, readiness advanced, time moved, seek
//    landed, ended, stalled, waiting, failed. Call them on the runtime thread.
//
// Events are "media element tasks": each `queue` appends one `JustMediaTask` (an event at the element or at a
// <source> child, or a deferred algorithm step) and calls `onTaskQueued`; the bindings post one host task per item and
// run it with `runNextTask()`. Without bindings, `drainTasks(_:)` runs them in order (pure Swift drivers).
//
// Timing model (the app's, measured on WKWebView with Safari's policy): `preload` never loads past metadata without
// autoplay / play() / a seek; metadata fires durationchange, resize, loadedmetadata; readiness fires loadeddata,
// canplay (+ playing when not paused), canplaythrough, then autoplay's play + playing.

import Foundation

/// One time range of `buffered` / `seekable` / `played`, in seconds.
nonisolated public struct JustTimeRange: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
}

/// A media element task: an event to fire (at the media element or a <source> child) or a deferred algorithm step.
nonisolated public enum JustMediaTask {
    case event(String, target: JustHostNode)
    case step(() -> Void)
}

/// The embedder's media backend. Every method has a default (inert) implementation.
nonisolated public protocol JustMediaHost: AnyObject {
    /// Fetch the resource's metadata (duration, natural size, tracks). Answer with `hostMetadata(...)` or
    /// `hostFetchFailed()`.
    func mediaLoadMetadata(_ media: JustMediaElement, url: String)
    /// Make the player (data past metadata). Answer with `hostReadiness(enough:)` as data arrives.
    func mediaStartPlayer(_ media: JustMediaElement)
    /// Drop the player and any fetch (the load algorithm restarted, or the element shut down).
    func mediaReleasePlayer(_ media: JustMediaElement)
    /// Run the native playback at `rate` (0 = stopped).
    func mediaApplyRate(_ media: JustMediaElement, rate: Double)
    /// Seek the player; answer with `hostSeeked()`.
    func mediaSeek(_ media: JustMediaElement, to time: Double)
    func mediaVolumeChanged(_ media: JustMediaElement, volume: Double, muted: Bool)
    /// Observable state changed. Native controls can update even when the player rate stays zero.
    func mediaPresentationChanged(_ media: JustMediaElement)
    /// The native player's position, nil when it has none.
    func mediaCurrentTime(_ media: JustMediaElement) -> Double?
    /// canPlayType's answer ("", "maybe", "probably"); nil = Just's table (WebKit iOS, `justMediaCanPlayType`).
    func mediaCanPlayType(_ type: String) -> String?
    /// The absolute URL of `src`; nil = cannot be resolved. Default: WHATWG URL parse against `base`.
    func mediaResolveURL(_ media: JustMediaElement, _ src: String, base: String?) -> String?
    /// Audible playback may start now (autoplay policy, transient user activation). Muted media always may.
    func mediaMayPlayAudible(_ media: JustMediaElement) -> Bool
}

nonisolated public extension JustMediaHost {
    func mediaLoadMetadata(_ media: JustMediaElement, url: String) {}
    func mediaStartPlayer(_ media: JustMediaElement) {}
    func mediaReleasePlayer(_ media: JustMediaElement) {}
    func mediaApplyRate(_ media: JustMediaElement, rate: Double) {}
    func mediaSeek(_ media: JustMediaElement, to time: Double) {}
    func mediaVolumeChanged(_ media: JustMediaElement, volume: Double, muted: Bool) {}
    func mediaPresentationChanged(_ media: JustMediaElement) {}
    func mediaCurrentTime(_ media: JustMediaElement) -> Double? { nil }
    func mediaCanPlayType(_ type: String) -> String? { nil }
    func mediaResolveURL(_ media: JustMediaElement, _ src: String, base: String?) -> String? {
        justMediaDefaultResolve(src, base: base)
    }
    func mediaMayPlayAudible(_ media: JustMediaElement) -> Bool { true }
}

/// HTML: an empty `src` is a failure; otherwise the URL parser against the document's URL.
nonisolated func justMediaDefaultResolve(_ src: String, base: String?) -> String? {
    if src.isEmpty { return nil }
    return WHATWGURL.parse(src, base: base)?.href
}

/// HTML §4.8.11.3 canPlayType with WebKit iOS's answers (the app's MediaTypeSupport, WKWebView capture 2026-09-30).
nonisolated public func justMediaCanPlayType(_ raw: String) -> String {
    let lower = raw.lowercased().trimmingCharacters(in: .whitespaces)
    guard !lower.isEmpty else { return "" }
    let parts = lower.split(separator: ";", omittingEmptySubsequences: false)
    let base = parts[0].trimmingCharacters(in: .whitespaces)
    guard justMediaPlayableTypes.contains(base) else { return "" }
    var codecs: String?
    for p in parts.dropFirst() {
        let kv = p.trimmingCharacters(in: .whitespaces)
        if kv.hasPrefix("codecs=") {
            codecs = String(kv.dropFirst("codecs=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
    }
    guard let codecs, !codecs.isEmpty else { return "maybe" }
    if base == "audio/ogg",
       !codecs.split(separator: ",").allSatisfy({ ["vorbis", "opus"].contains($0.trimmingCharacters(in: .whitespaces)) }) {
        return ""
    }
    for codec in codecs.split(separator: ",") {
        let c = codec.trimmingCharacters(in: .whitespaces)
        let family = c.split(separator: ".").first.map(String.init) ?? c
        if !justMediaKnownCodecs.contains(family) { return "" }
    }
    return "probably"
}

nonisolated let justMediaPlayableTypes: Set<String> = [
    "video/mp4", "video/x-m4v", "video/quicktime", "video/3gpp", "video/3gpp2", "video/mpeg",
    "video/mp2t", "application/vnd.apple.mpegurl", "application/x-mpegurl",
    "audio/mpegurl", "audio/x-mpegurl", "audio/mpeg", "audio/mp3", "audio/mp4",
    "audio/x-m4a", "audio/aac", "audio/aacp", "audio/x-aac", "audio/wav", "audio/x-wav",
    "audio/wave", "audio/aiff", "audio/x-aiff", "audio/flac", "audio/x-flac", "audio/3gpp", "audio/ogg",
]
nonisolated let justMediaKnownCodecs: Set<String> = ["avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "mp4a", "ac-3", "ec-3",
                                                      "alac", "flac", "mp3", "aac", "1", "opus", "vorbis"]

/// One media element (`<video>` / `<audio>`): HTML's state machine over a host node and a `JustMediaHost`.
nonisolated public final class JustMediaElement {
    public static let networkEmpty = 0, networkIdle = 1, networkLoading = 2, networkNoSource = 3
    public static let haveNothing = 0, haveMetadata = 1, haveCurrentData = 2, haveFutureData = 3, haveEnoughData = 4

    /// What play() answers (the bindings turn it into a promise).
    public enum PlayOutcome: Equatable, Sendable {
        case pending          // settles with the next playing (resolve) / pause, emptied, abort (AbortError), error
        case resolved         // already playing with data: resolve now
        case notAllowed       // NotAllowedError (audible playback refused by the host's policy)
        case notSupported     // NotSupportedError (MEDIA_ERR_SRC_NOT_SUPPORTED)
    }

    public private(set) weak var node: JustHostNode?
    /// The bindings re-point `node` at the host object a later lookup brings (a host whose objects are recreated).
    func rebind(_ n: JustHostNode) { if node !== n { node = n } }
    /// Whether the element will still queue events by itself (playing, loading, events queued): the bindings keep the
    /// node's host object alive meanwhile (WebKit: a media element with pending activity is not collected).
    var hasPendingActivity: Bool { !paused || networkState == Self.networkLoading || !tasks.isEmpty }
    public let isVideo: Bool
    public weak var host: JustMediaHost?
    /// The document URL `src` resolves against (the bindings set it from the node document).
    public var baseURL: String?

    // IDL-visible state
    public private(set) var networkState = 0
    public private(set) var readyState = 0
    public private(set) var paused = true
    public private(set) var seeking = false
    /// MediaError code (0 = none; 1 aborted, 2 network, 3 decode, 4 src not supported).
    public private(set) var errorCode = 0
    public private(set) var currentSrc = ""
    public private(set) var duration = Double.nan
    public private(set) var videoWidth = 0.0
    public private(set) var videoHeight = 0.0
    public private(set) var muted: Bool
    public private(set) var volume = 1.0
    public private(set) var playbackRate = 1.0
    public private(set) var defaultPlaybackRate = 1.0
    public var preservesPitch = true
    /// Ranges the host reports (nil = derived: buffered empty, seekable [0, duration] once metadata is known).
    public var hostBuffered: [JustTimeRange]?
    public var hostSeekable: [JustTimeRange]?

    /// Called once per queued task (the bindings post a host task for it).
    var onTaskQueued: ((JustMediaTask) -> Void)?
    private(set) var tasks: [JustMediaTask] = []

    private var endedPlayback = false
    private var autoplayingFlag = true
    private var officialPosition = 0.0
    private var hasAudio: Bool?
    private var sawLoadedData = false

    // Resource
    private var generation = 0
    private var lastSrcAttribute: String?
    private var sourceMode = false
    private var pendingSources: [JustHostNode] = []
    private weak var currentSourceNode: JustHostNode?
    private var assetURL: String?
    private var metadataLoaded = false
    private var dataRequested = false
    private var preparedToPlay = false       // WebKit's m_havePreparedToPlay: load() ran
    private var suspendedBeforeMetadata = false
    private var playerStarted = false
    private var playerReady = false
    private var pendingSeek: Double?
    private var appliedRate = 0.0
    // played ranges
    private var playedRanges: [JustTimeRange] = []
    private var playStart: Double?

    public init(node: JustHostNode, host: JustMediaHost? = nil) {
        self.node = node
        self.isVideo = node.justLocalName == "video"
        self.host = host
        // HTML: the muted IDL attribute starts as the presence of the content attribute.
        self.muted = justDOMAttr(node, "muted") != nil
    }

    // MARK: Attributes

    private func attr(_ name: String) -> String? { node.flatMap { justDOMAttr($0, name) } }
    public var loop: Bool { attr("loop") != nil }
    private var autoplayAttribute: Bool { attr("autoplay") != nil }
    private var preloadNone: Bool { attr("preload")?.trimmingCharacters(in: .whitespaces).lowercased() == "none" }
    public var ended: Bool { endedPlayback && !loop }

    private var mayPlayWithoutGesture: Bool { muted || hasAudio == false || (host?.mediaMayPlayAudible(self) ?? true) }
    private var autoplayEligible: Bool { autoplayAttribute && autoplayingFlag && paused && mayPlayWithoutGesture }

    public func canPlayType(_ type: String) -> String { host?.mediaCanPlayType(type) ?? justMediaCanPlayType(type) }

    // MARK: Tasks

    private func queue(_ type: String, at target: JustHostNode? = nil) {
        guard let t = target ?? node else { return }
        enqueue(.event(type, target: t))
    }

    private func enqueue(_ t: JustMediaTask) {
        tasks.append(t)
        onTaskQueued?(t)
    }

    /// Takes the oldest queued task: a step runs here and nil is returned; an event is returned for the caller to fire.
    public func runNextTask() -> (type: String, target: JustHostNode)? {
        guard !tasks.isEmpty else { return nil }
        switch tasks.removeFirst() {
        case .step(let f): f(); return nil
        case .event(let type, let target): return (type, target)
        }
    }

    /// Runs every queued task in order (including ones queued meanwhile); `fire` receives each event.
    public func drainTasks(_ fire: (String, JustHostNode) -> Void) {
        while !tasks.isEmpty {
            if let e = runNextTask() { fire(e.type, e.target) }
        }
    }

    /// Drops the queue (shutdown).
    func discardTasks() { tasks.removeAll() }

    // MARK: DOM hooks

    /// The element is in the document: start resource selection the first time, reload when `src` changed since the
    /// last look, pick up <source> children inserted later.
    public func noteConnected() {
        let src = attr("src")
        if let src, src != lastSrcAttribute {
            invokeLoad()
        } else if networkState == Self.networkEmpty, hasSourceChild {
            selectResource()
        }
    }

    /// The element left its document: HTML pauses it.
    public func noteDisconnected() {
        if !paused { pause() }
    }

    /// `src` was set (HTML: setting `src` always runs the load algorithm).
    public func srcAttributeWasSet() { invokeLoad() }

    private var sourceChildren: [JustHostNode] {
        var out: [JustHostNode] = []
        var c = node?.justFirstChild
        while let n = c {
            if n.justKind == .element, n.justLocalName == "source" { out.append(n) }
            c = n.justNextSibling
        }
        return out
    }
    private var hasSourceChild: Bool { !sourceChildren.isEmpty }

    // MARK: Load algorithm (HTML §4.8.11.4)

    /// The load() method: the load algorithm, then WebKit's prepareToPlay (an explicit load() asks for data whatever
    /// `preload` says).
    public func load() {
        invokeLoad()
        preparedToPlay = true
        dataRequested = true
    }

    func invokeLoad() {
        generation += 1
        lastSrcAttribute = attr("src")
        if networkState == Self.networkLoading || networkState == Self.networkIdle { queue("abort") }
        if networkState != Self.networkEmpty {
            queue("emptied")
            releasePlayer()
            metadataLoaded = false
            readyState = Self.haveNothing
            if !paused { notePlayedEnd() }
            paused = true
            seeking = false
            if officialPosition != 0 {
                officialPosition = 0
                queue("timeupdate")
            }
            duration = .nan
            videoWidth = 0; videoHeight = 0
        }
        playbackRate = defaultPlaybackRate
        errorCode = 0
        autoplayingFlag = true
        endedPlayback = false
        sawLoadedData = false
        dataRequested = false
        preparedToPlay = false
        suspendedBeforeMetadata = false
        hasAudio = nil
        pendingSeek = nil
        playedRanges = []
        selectResource()
    }

    /// Resource selection, up to "await a stable state" (the rest runs as a queued step).
    private func selectResource() {
        networkState = Self.networkNoSource
        let gen = generation
        enqueue(.step { [weak self] in
            guard let self, self.generation == gen else { return }
            self.selectResourceStable()
        })
    }

    private func resolve(_ src: String) -> String? {
        if let host { return host.mediaResolveURL(self, src, base: baseURL) }
        return justMediaDefaultResolve(src, base: baseURL)
    }

    private func selectResourceStable() {
        guard node != nil else { return }
        if let src = attr("src") {
            sourceMode = false
            lastSrcAttribute = src
            networkState = Self.networkLoading
            queue("loadstart")
            guard let url = resolve(src) else { mediaSourceFailed(); return }
            currentSrc = url
            fetch(url)
        } else if hasSourceChild {
            sourceMode = true
            networkState = Self.networkLoading
            queue("loadstart")
            pendingSources = sourceChildren
            tryNextSource()
        } else {
            networkState = Self.networkEmpty
        }
    }

    private func tryNextSource() {
        while !pendingSources.isEmpty {
            let source = pendingSources.removeFirst()
            guard let src = justDOMAttr(source, "src"), let url = resolve(src) else {
                queue("error", at: source)
                continue
            }
            if let type = justDOMAttr(source, "type")?.trimmingCharacters(in: .whitespaces), !type.isEmpty,
               canPlayType(type).isEmpty {
                queue("error", at: source)
                continue
            }
            currentSourceNode = source
            currentSrc = url
            fetch(url)
            return
        }
        // No candidate left: wait for a new <source> (no error at the media element).
        networkState = Self.networkNoSource
    }

    /// The host could not fetch / open the resource (before metadata).
    private func fetchFailed() {
        if sourceMode {
            if let source = currentSourceNode { queue("error", at: source) }
            currentSourceNode = nil
            tryNextSource()
        } else {
            mediaSourceFailed()
        }
    }

    /// "Dedicated media source failure steps": MEDIA_ERR_SRC_NOT_SUPPORTED (pending play() promises are rejected with
    /// NotSupportedError when `error` fires).
    private func mediaSourceFailed() {
        errorCode = 4
        networkState = Self.networkNoSource
        queue("error")
    }

    // MARK: Resource fetch

    private func fetch(_ url: String) {
        assetURL = url
        if preloadNone && !autoplayAttribute && (!dataRequested || preparedToPlay) {
            // preload=none: NETWORK_IDLE + suspend, then wait for the implementation-defined event (play(), a seek,
            // load()). After load() that event already happened: WebKit still fires this suspend, then resumes.
            networkState = Self.networkIdle
            suspendedBeforeMetadata = true
            queue("suspend")
            if !dataRequested { return }
        }
        loadMetadata()
    }

    private func loadMetadata() {
        suspendedBeforeMetadata = false
        guard let url = assetURL else { return }
        networkState = Self.networkLoading
        host?.mediaLoadMetadata(self, url: url)
    }

    // MARK: Host -> Just

    /// The resource's metadata arrived. `duration` = .infinity for a live stream; video size 0 = none.
    public func hostMetadata(duration seconds: Double, videoWidth w: Double = 0, videoHeight hgt: Double = 0,
                             hasAudio audio: Bool? = nil) {
        guard networkState == Self.networkLoading, !metadataLoaded else { return }
        metadataLoaded = true
        hasAudio = audio
        let d = seconds.isNaN ? Double.infinity : seconds
        if !(d == duration) {
            duration = d
            queue("durationchange")
        }
        if isVideo, w > 0, hgt > 0 {
            videoWidth = w; videoHeight = hgt
            queue("resize")
        }
        readyState = Self.haveMetadata
        queue("loadedmetadata")
        if let target = pendingSeek, duration.isFinite, target > duration { pendingSeek = duration }
        if dataRequested || !paused || autoplayEligible {
            startPlayer()
        } else {
            networkState = Self.networkIdle
            queue("suspend")
        }
    }

    /// The host could not open the resource (before metadata).
    public func hostFetchFailed() {
        guard !metadataLoaded, networkState == Self.networkLoading else { return }
        fetchFailed()
    }

    /// The player has data: `enough` = it can play through (HAVE_ENOUGH_DATA), else HAVE_FUTURE_DATA.
    public func hostReadiness(enough: Bool) {
        guard playerStarted else { return }
        if !playerReady {
            playerReady = true
            if let target = pendingSeek {
                pendingSeek = nil
                host?.mediaSeek(self, to: target)
            }
        }
        advanceReadiness(enough: enough)
    }

    /// A network / decode error during playback (code 2 / 3); before metadata it is a fetch failure.
    public func hostPlaybackFailed(code: Int) {
        if readyState < Self.haveMetadata { hostFetchFailed(); return }
        errorCode = code
        networkState = Self.networkIdle
        queue("error")
        releasePlayer()
    }

    /// Buffer underrun while playing: HAVE_CURRENT_DATA + `waiting` (hostReadiness brings it back).
    public func hostWaiting() {
        guard !paused, !seeking, readyState >= Self.haveFutureData else { return }
        readyState = Self.haveCurrentData
        queue("waiting")
        applyRate()
    }

    public func hostStalled() { queue("stalled") }

    /// The playback position moved (periodic, ~4 Hz in the app): `timeupdate` while playing.
    public func hostTimeUpdate(_ time: Double) {
        guard !paused, !seeking, time.isFinite else { return }
        officialPosition = max(0, time)
        queue("timeupdate")
    }

    /// A seek asked with `mediaSeek` landed: timeupdate + seeked.
    public func hostSeeked() {
        guard seeking else { return }
        seeking = false
        if !paused { playStart = officialPosition }
        queue("timeupdate")
        queue("seeked")
        applyRate()
    }

    /// Playback reached the end of the resource.
    public func hostEnded() {
        if loop { seekInternal(0); return }
        if duration.isFinite { officialPosition = duration }
        notePlayedEnd()
        endedPlayback = true
        queue("timeupdate")
        if !paused {
            paused = true
            queue("pause")
        }
        queue("ended")
        applyRate()
    }

    /// The natural size changed after metadata.
    public func hostResize(width w: Double, height hgt: Double) {
        guard isVideo, w > 0, hgt > 0, w != videoWidth || hgt != videoHeight else { return }
        let had = videoWidth > 0
        videoWidth = w; videoHeight = hgt
        if readyState > Self.haveNothing, had { queue("resize") }
    }

    /// The duration changed (a live stream ended, a longer duration was learned).
    public func hostDurationChanged(_ seconds: Double) {
        guard readyState >= Self.haveMetadata, !(seconds == duration) else { return }
        duration = seconds
        queue("durationchange")
    }

    // MARK: Player

    private func startPlayer() {
        guard !playerStarted, metadataLoaded else { return }
        networkState = Self.networkLoading
        playerStarted = true
        playerReady = false
        host?.mediaStartPlayer(self)
    }

    private func releasePlayer() {
        if playerStarted || assetURL != nil { host?.mediaReleasePlayer(self) }
        playerStarted = false
        playerReady = false
        appliedRate = 0
    }

    /// Stops everything (the element is gone, the page is torn down). No events.
    public func shutdown() {
        generation += 1
        releasePlayer()
        assetURL = nil
        discardTasks()
    }

    /// Readiness past HAVE_CURRENT_DATA in WebKit's order: loadeddata, canplay (+ playing when not paused),
    /// canplaythrough, then autoplay's play + playing.
    private func advanceReadiness(enough: Bool) {
        if readyState < Self.haveCurrentData { readyState = Self.haveCurrentData }
        if !sawLoadedData {
            sawLoadedData = true
            queue("loadeddata")
            if preparedToPlay, paused, !autoplayEligible, networkState == Self.networkLoading {
                // Prepared by load() but not playing: WebKit stops buffering after the first frame.
                networkState = Self.networkIdle
                queue("suspend")
            }
        }
        if readyState < Self.haveFutureData {
            readyState = Self.haveFutureData
            queue("canplay")
            if !paused { queue("playing") }
        }
        if enough, readyState < Self.haveEnoughData {
            readyState = Self.haveEnoughData
            queue("canplaythrough")
            if autoplayEligible {
                paused = false
                playStart = officialPosition
                queue("play")
                queue("playing")
            }
        }
        applyRate()
    }

    private func applyRate() {
        let run = !paused && readyState >= Self.haveFutureData && !endedPlayback && !seeking && playerStarted
        let rate = run ? playbackRate : 0
        guard rate != appliedRate else { return }
        appliedRate = rate
        host?.mediaApplyRate(self, rate: rate)
    }

    private func ensurePlayerForPlayback() {
        if suspendedBeforeMetadata {
            loadMetadata()
        } else if metadataLoaded, !playerStarted {
            startPlayer()
        }
    }

    // MARK: Playing / pausing / seeking

    /// The play() method's internal steps.
    public func play() -> PlayOutcome {
        guard mayPlayWithoutGesture else { return .notAllowed }
        if errorCode == 4 { return .notSupported }
        if networkState == Self.networkEmpty { selectResource() }
        dataRequested = true
        ensurePlayerForPlayback()
        if endedPlayback { seekInternal(0) }
        var outcome = PlayOutcome.pending
        if paused {
            paused = false
            playStart = currentTime
            queue("play")
            if readyState <= Self.haveCurrentData {
                queue("waiting")
            } else {
                queue("playing")
            }
        } else if readyState >= Self.haveFutureData {
            outcome = .resolved
        }
        autoplayingFlag = false
        applyRate()
        return outcome
    }

    /// The pause() method's internal steps.
    public func pause() {
        if networkState == Self.networkEmpty { selectResource() }
        autoplayingFlag = false
        if !paused {
            officialPosition = currentTime
            notePlayedEnd()
            paused = true
            queue("timeupdate")
            queue("pause")
        }
        applyRate()
    }

    public var currentTime: Double {
        if seeking || !playerReady || endedPlayback { return officialPosition }
        if let t = host?.mediaCurrentTime(self), t.isFinite { return max(0, t) }
        return officialPosition
    }

    /// Setting currentTime: before metadata it is the default playback start position, else a seek.
    public func setCurrentTime(_ t: Double) {
        guard t.isFinite else { return }
        if readyState == Self.haveNothing {
            officialPosition = max(0, t)
            return
        }
        seekInternal(t)
    }

    /// HTML "seek": `seeking` now and the `seeking` event; timeupdate + seeked when the host's seek lands.
    private func seekInternal(_ t: Double) {
        var target = max(0, t)
        if duration.isFinite { target = min(target, duration) }
        if !paused { notePlayedEnd() }
        seeking = true
        endedPlayback = false
        officialPosition = target
        queue("seeking")
        dataRequested = true
        if playerStarted, playerReady {
            host?.mediaSeek(self, to: target)
        } else {
            pendingSeek = target
            ensurePlayerForPlayback()
        }
        applyRate()
    }

    // MARK: Volume / rate

    public func setMuted(_ value: Bool) {
        guard value != muted else { return }
        muted = value
        host?.mediaVolumeChanged(self, volume: volume, muted: muted)
        queue("volumechange")
        applyRate()
    }

    /// `value` in [0, 1] (the bindings throw IndexSizeError otherwise).
    public func setVolume(_ value: Double) {
        guard value.isFinite, value != volume else { return }
        volume = max(0, min(1, value))
        host?.mediaVolumeChanged(self, volume: volume, muted: muted)
        queue("volumechange")
    }

    public func setPlaybackRate(_ rate: Double) {
        guard rate.isFinite, rate != playbackRate else { return }
        playbackRate = rate
        queue("ratechange")
        applyRate()
    }

    public func setDefaultPlaybackRate(_ rate: Double) {
        guard rate.isFinite, rate != defaultPlaybackRate else { return }
        defaultPlaybackRate = rate
        queue("ratechange")
    }

    // MARK: Time ranges

    public var buffered: [JustTimeRange] { hostBuffered ?? [] }

    public var seekable: [JustTimeRange] {
        if let s = hostSeekable { return s }
        return readyState >= Self.haveMetadata && duration.isFinite ? [JustTimeRange(0, duration)] : []
    }

    /// The ranges played so far (normalized: sorted, overlapping ranges merged), including the current run.
    public var played: [JustTimeRange] {
        var all = playedRanges
        if !paused, let s = playStart { all.append(JustTimeRange(min(s, currentTime), max(s, currentTime))) }
        return justMediaNormalize(all)
    }

    private func notePlayedEnd() {
        guard let s = playStart else { return }
        let e = officialPosition
        playedRanges.append(JustTimeRange(min(s, e), max(s, e)))
        playStart = nil
    }
}

/// Sorted, overlapping or touching ranges merged, empty ranges dropped (HTML "normalized TimeRanges object").
nonisolated func justMediaNormalize(_ rs: [JustTimeRange]) -> [JustTimeRange] {
    let sorted = rs.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
    var out: [JustTimeRange] = []
    for r in sorted {
        if let last = out.last, r.start <= last.end {
            out[out.count - 1].end = max(last.end, r.end)
        } else {
            out.append(r)
        }
    }
    return out
}
