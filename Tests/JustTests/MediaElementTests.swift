// MediaElementTests — BRG-18. The media element state machine (DOM/MediaElement.swift) and its bindings
// (DOM/HTMLMediaElement+Host.swift, Tools/just-idl/Overlay/brg18.idl) driven by a FAKE `JustMediaHost`: the spec's event
// order (loadstart, durationchange, loadedmetadata, loadeddata, canplay, canplaythrough, play, playing, timeupdate,
// pause, ended, error) through `justDispatchHostEvent`, play() promises, MediaError, TimeRanges, reflection, texts.

import XCTest
@testable import Just

/// Records what Just asked of the host.
nonisolated final class FakeMediaHost: JustMediaHost {
    var calls: [String] = []
    var position: Double?
    var audibleAllowed = true
    var pausedPresentations: [Bool] = []
    func mediaLoadMetadata(_ media: JustMediaElement, url: String) { calls.append("load \(url)") }
    func mediaStartPlayer(_ media: JustMediaElement) { calls.append("start") }
    func mediaReleasePlayer(_ media: JustMediaElement) { calls.append("release") }
    func mediaApplyRate(_ media: JustMediaElement, rate: Double) { calls.append("rate \(rate)") }
    func mediaSeek(_ media: JustMediaElement, to time: Double) { calls.append("seek \(time)") }
    func mediaVolumeChanged(_ media: JustMediaElement, volume: Double, muted: Bool) { calls.append("volume \(volume) \(muted)") }
    func mediaPresentationChanged(_ media: JustMediaElement) { pausedPresentations.append(media.paused) }
    func mediaCurrentTime(_ media: JustMediaElement) -> Double? { position }
    func mediaMayPlayAudible(_ media: JustMediaElement) -> Bool { audibleAllowed }
}

final class MediaElementTests: XCTestCase {
    private var rt: JustRuntime!
    private var ctx: JustContext!
    private var doc: FakeNode!
    private var host: FakeMediaHost!
    private var h: JustHeapPtr { rt.heap }

    override func setUp() {
        var o = JustOptions(); o.globalScope = .window
        rt = JustRuntime(options: o)
        ctx = rt.newContext()
        doc = FakeNode.document()
        ctx.attachDocument(doc)
        host = FakeMediaHost()
        ctx.mediaHost = host
    }
    override func tearDown() {
        ctx = nil; rt.teardown(); rt = nil; doc = nil; host = nil
    }

    private func run(_ src: String) -> String {
        let v = ctx.eval(source: "(function(){ try { \(src) } catch (e) { return (e instanceof DOMException ? 'D:' : '') + e.name + ': ' + e.message } })()", filename: "t.js")
        defer { justFree(h, v) }
        if v.isException {
            let e = justTakeException(h); defer { justFree(h, e) }
            return justErrorText(h, e)
        }
        if v.isUndefined { return "undefined" }
        return justToSwiftString(h, justToString(h, justDupped(v))) ?? "?"
    }
    private func check(_ src: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(run(src), expected, src, file: file, line: line)
    }
    private func pump() { _ = ctx.drainMicrotasks(); _ = rt.runLoop() }

    /// The media element of global `v`.
    private func media(_ name: String = "v") -> JustMediaElement {
        let w = ctx.eval(source: name, filename: "t.js")
        defer { justFree(h, w) }
        return ctx.mediaElement(for: ctx.hostNode(w)!)!
    }

    private let logJS = """
    globalThis.log = [];
    globalThis.types = ['loadstart','progress','suspend','abort','error','emptied','stalled','loadedmetadata','loadeddata',
                 'canplay','canplaythrough','playing','waiting','seeking','seeked','ended','durationchange','timeupdate',
                 'play','pause','ratechange','resize','volumechange'];
    globalThis.listen = function (t) { types.forEach(function (ty) { t.addEventListener(ty, function (e) {
        log.push(e.type + (e.isTrusted ? '' : '!') + (e.bubbles ? '^' : '')); }); }); };
    """

    func testAudioFactoryCreatesAndLoadsDetachedMedia() {
        check("""
            globalThis.v = new Audio('tone.wav');
            const empty = new Audio(undefined);
            return [v instanceof Audio, v instanceof HTMLAudioElement, Audio.prototype === HTMLAudioElement.prototype,
                    v.ownerDocument === document, v.isConnected, v.preload, v.getAttribute('src'),
                    v.networkState, empty.hasAttribute('src'), empty.preload, Audio.length].join('|');
            """, "true|true|true|true|false|auto|tone.wav|3|false|auto|0")
        pump()
        XCTAssertEqual(host.calls, ["load https://example.test/tone.wav"])
        check("return v.currentSrc", "https://example.test/tone.wav")
        check("""
            try { Audio(); return 'called'; } catch (error) { return error.name; }
            """, "TypeError")
    }

    func testImageFactoryDimensionsAndSubclass() {
        check("""
            const image = new Image(undefined, 24);
            const large = new Image(-1, null);
            class Thumbnail extends Image { constructor() { super(32, 20); } }
            const thumbnail = new Thumbnail();
            return [Image.prototype === HTMLImageElement.prototype, Image.length, image.ownerDocument === document,
                    image.isConnected, image.hasAttribute('width'), image.height,
                    large.getAttribute('width'), large.getAttribute('height'),
                    thumbnail instanceof Thumbnail, thumbnail instanceof HTMLImageElement,
                    thumbnail.width, thumbnail.height].join('|');
            """, "true|0|true|false|false|24|4294967295|0|true|true|32|20")
        check("""
            try { Image(10); return 'called'; } catch (error) { return error.name; }
            """, "TypeError")
    }

    func testFactoryUsesNewTargetPrototypeWithoutLosingTheNodeBrand() {
        check("""
            const order = [];
            const target = new Proxy(function () {}, { get(_, name) {
                if (name === 'prototype') { order.push('prototype'); return { marker: 'retained' }; }
            } });
            const image = Reflect.construct(Image, [{ valueOf() { order.push('width'); return 10; } }], target);
            const width = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, 'width').get;
            return [order.join(','), Object.getPrototypeOf(image).marker, width.call(image)].join('|');
            """, "width,prototype|retained|10")

        let other = ctx.newRealm()
        let otherDoc = FakeNode.document()
        other.attachDocument(otherDoc)
        ctx.set(ctx.global, "other", ctx.retain(other.global))
        withExtendedLifetime(otherDoc) {
            check("""
                const target = other.eval('(function Target(){})');
                target.prototype = null;
                const image = Reflect.construct(Image, [65], target);
                const foreign = new other.Image(16, 9);
                return [Object.getPrototypeOf(image) === other.HTMLImageElement.prototype,
                        image.ownerDocument === document, image.width,
                        foreign.ownerDocument === other.document, foreign instanceof other.Image].join('|');
                """, "true|true|65|true|true")
        }
    }

    // MARK: Event order

    func testAutoplayEventOrder() {
        check(logJS + """
            globalThis.v = document.createElement('video'); listen(v);
            v.autoplay = true; v.defaultMuted = true;
            document.body.appendChild(v);
            v.src = 'movie.mp4';
            return v.networkState + ' ' + v.readyState + ' ' + v.paused + ' ' + v.muted
            """, "3 0 true true")
        pump()
        XCTAssertEqual(host.calls, ["load https://example.test/movie.mp4"])
        check("return log.join() + ' | ' + v.networkState + ' ' + v.currentSrc", "loadstart | 2 https://example.test/movie.mp4")
        let m = media()
        m.hostMetadata(duration: 10, videoWidth: 640, videoHeight: 360, hasAudio: true)
        pump()
        check("return log.join() + ' | ' + v.readyState + ' ' + v.duration + ' ' + v.videoWidth + 'x' + v.videoHeight",
              "loadstart,durationchange,resize,loadedmetadata | 1 10 640x360")
        XCTAssertEqual(host.calls.last, "start")
        m.hostReadiness(enough: true)
        pump()
        check("return log.slice(4).join() + ' | ' + v.readyState + ' ' + v.paused",
              "loadeddata,canplay,canplaythrough,play,playing | 4 false")
        XCTAssertEqual(host.calls.last, "rate 1.0")
        host.position = 2.5
        m.hostTimeUpdate(2.5)
        pump()
        check("return log.slice(9).join() + ' ' + v.currentTime", "timeupdate 2.5")
        m.hostEnded()
        pump()
        check("return log.join() + ' | ' + v.ended + ' ' + v.paused + ' ' + v.currentTime",
              "loadstart,durationchange,resize,loadedmetadata,loadeddata,canplay,canplaythrough,play,playing,timeupdate,"
              + "timeupdate,pause,ended | true true 10")
        XCTAssertEqual(host.calls.last, "rate 0.0")
        check("var p = v.played; return p.length + ' ' + p.start(0) + ' ' + p.end(0)", "1 0 10")
    }

    func testSettingContentSourceUsesDocumentBaseURL() {
        check(logJS + """
            const base = document.createElement('base');
            base.href = '/media/';
            document.head.appendChild(base);
            globalThis.v = document.createElement('video');
            listen(v);
            v.setAttribute('src', 'clip.mp4');
            return v.src;
            """, "https://example.test/media/clip.mp4")
        pump()
        XCTAssertEqual(host.calls, ["load https://example.test/media/clip.mp4"])
        check("return log.join()", "loadstart")
    }

    func testControlPresentationUpdatesBeforeAnyPlayerRateChange() {
        check("""
            globalThis.v = document.createElement('audio');
            v.muted = true;
            v.src = 'clip.m4a';
            v.play().catch(() => {});
            return v.paused;
            """, "false")
        XCTAssertEqual(host.pausedPresentations.last, false)
        XCTAssertFalse(host.calls.contains(where: { $0.hasPrefix("rate ") }))

        check("v.pause(); return v.paused", "true")
        XCTAssertEqual(host.pausedPresentations.last, true)
        XCTAssertFalse(host.calls.contains(where: { $0.hasPrefix("rate ") }))
    }

    func testPlayPromiseAndPauseOrder() {
        check(logJS + """
            globalThis.v = document.createElement('audio'); listen(v);
            v.src = 'https://media.test/a.mp3';
            return Object.prototype.toString.call(v) + ' ' + (v instanceof HTMLAudioElement) + ' ' + (v instanceof HTMLMediaElement)
            """, "[object HTMLAudioElement] true true")
        pump()
        let m = media()
        m.hostMetadata(duration: 30)
        pump()
        // preload=auto without autoplay / play(): metadata, then suspend (no player).
        check("return log.join() + ' ' + v.networkState", "loadstart,durationchange,loadedmetadata,suspend 1")
        XCTAssertFalse(host.calls.contains("start"))
        check("""
            log = []; globalThis.p1 = v.play();
            p1.then(function () { log.push('p1 resolved'); }, function (e) { log.push('p1 ' + e.name); });
            return v.paused
            """, "false")
        XCTAssertEqual(host.calls.last, "start")
        pump()
        check("return log.join()", "play,waiting")
        m.hostReadiness(enough: true)
        pump()
        check("return log.join()", "play,waiting,loadeddata,canplay,playing,p1 resolved,canplaythrough")
        // Already playing with data: resolves now.
        check("log = []; v.play().then(function () { log.push('p2 resolved'); }); return ''", "")
        pump()
        check("return log.join()", "p2 resolved")
        // pause(): timeupdate, pause.
        check("log = []; v.pause(); return v.paused", "true")
        pump()
        check("return log.join()", "timeupdate,pause")
        // A play() still waiting for data is rejected by pause() with AbortError (taken when `pause` was queued).
        check("""
            log = []; v.load();
            var p3 = v.play(); p3.catch(function (e) { log.push('p3 ' + e.name + ': ' + e.message); });
            v.pause(); return ''
            """, "")
        pump()
        check("return log.join()", "abort,emptied,play,waiting,timeupdate,pause,p3 AbortError: The operation was aborted.,loadstart")
    }

    func testSourceErrorRejectsNotSupported() {
        check(logJS + """
            globalThis.v = document.createElement('video'); listen(v);
            v.src = 'https://media.test/broken.mp4';
            globalThis.p = v.play(); p.catch(function (e) { log.push('p ' + e.name + ': ' + e.message); });
            return ''
            """, "")
        pump()
        media().hostFetchFailed()
        pump()
        check("return log.join() + ' | ' + v.networkState + ' ' + v.error.code + ' ' + v.error.message + ' ' + (v.error === v.error)",
              "play,waiting,loadstart,error,p NotSupportedError: The operation is not supported. | 3 4 The operation is not supported. true")
        check("return v.error.MEDIA_ERR_SRC_NOT_SUPPORTED + ' ' + MediaError.MEDIA_ERR_DECODE + ' ' + Object.prototype.toString.call(v.error)",
              "4 3 [object MediaError]")
        // play() after the source failed rejects at once.
        check("log = []; v.play().catch(function (e) { log.push(e.name); }); return ''", "")
        pump()
        check("return log.join()", "NotSupportedError")
        // An empty src fails without asking the host.
        let before = host.calls.count
        check("log = []; v.src = ''; return ''", "")
        pump()
        check("return log.join() + ' ' + v.error.code", "emptied,loadstart,error 4")
        XCTAssertEqual(host.calls.count, before + 1)   // only the release of the earlier resource
    }

    func testSourceChildrenFallback() {
        check(logJS + """
            globalThis.v = document.createElement('video'); listen(v);
            var s1 = document.createElement('source'); s1.setAttribute('src', 'a.webm'); s1.setAttribute('type', 'video/webm');
            s1.addEventListener('error', function () { log.push('s1 error'); });
            var s2 = document.createElement('source'); s2.setAttribute('src', 'b.mp4'); s2.setAttribute('type', 'video/mp4');
            v.append(s1, s2); v.load(); return ''
            """, "")
        pump()
        check("return log.join() + ' ' + v.currentSrc", "loadstart,s1 error https://example.test/b.mp4")
        XCTAssertEqual(host.calls.last, "load https://example.test/b.mp4")
    }

    func testAudiblePolicyAndSeek() {
        host.audibleAllowed = false
        check(logJS + """
            globalThis.v = document.createElement('video'); listen(v);
            v.src = 'm.mp4';
            v.play().catch(function (e) { log.push(e.name + ': ' + e.message); }); return ''
            """, "")
        pump()
        check("return log.join()", "NotAllowedError: The request is not allowed by the user agent or the platform in the current context, possibly because the user denied permission.,loadstart")
        // Muted media may play.
        check("log = []; v.muted = true; v.play(); return v.paused", "false")
        let m = media()
        m.hostMetadata(duration: 8)
        m.hostReadiness(enough: false)
        pump()
        check("return log.join() + ' ' + v.readyState", "volumechange,play,waiting,durationchange,loadedmetadata,loadeddata,canplay,playing 3")
        check("log = []; v.currentTime = 99; return v.seeking + ' ' + v.currentTime", "true 8")
        XCTAssertEqual(host.calls.last, "rate 0.0")
        XCTAssertTrue(host.calls.contains("seek 8.0"))
        m.hostSeeked()
        pump()
        check("return log.join() + ' ' + v.seeking", "seeking,timeupdate,seeked false")
        check("log = []; v.playbackRate = 2; v.volume = 0.5; return v.playbackRate + ' ' + v.volume", "2 0.5")
        pump()
        check("return log.join()", "ratechange,volumechange")
        XCTAssertEqual(host.calls.suffix(2), ["rate 2.0", "volume 0.5 true"])
    }

    // MARK: Surface

    func testSurfaceAndReflection() {
        check("""
            var v = document.createElement('video');
            return [v instanceof HTMLVideoElement, v instanceof HTMLMediaElement, v instanceof Element,
                    Object.getPrototypeOf(HTMLVideoElement.prototype) === HTMLMediaElement.prototype,
                    Object.getPrototypeOf(HTMLMediaElement.prototype) === HTMLElement.prototype,
                    HTMLMediaElement.HAVE_ENOUGH_DATA, HTMLMediaElement.prototype.NETWORK_NO_SOURCE, v.HAVE_METADATA].join()
            """, "true,true,true,true,true,4,3,1")
        check("""
            var v = document.createElement('video');
            return [v.paused, v.duration, v.currentTime, v.volume, v.muted, v.error, v.readyState, v.networkState, v.preload,
                    v.crossOrigin, v.src === '', v.currentSrc === '', v.ended, v.seeking, v.playbackRate, v.defaultPlaybackRate,
                    v.buffered.length, v.seekable.length, v.played.length, v.videoWidth, v.width, v.preservesPitch].join()
            """, "true,NaN,0,1,false,,0,0,auto,,true,true,false,false,1,1,0,0,0,0,0,true")
        check("""
            var v = document.createElement('video');
            v.loop = true; v.controls = true; v.playsInline = true; v.crossOrigin = 'USE-CREDENTIALS'; v.preload = 'NONE';
            v.width = 320; v.poster = 'p.png';
            var a = [v.getAttribute('loop'), v.getAttribute('controls'), v.hasAttribute('playsinline'), v.crossOrigin,
                     v.preload, v.width, v.getAttribute('width'), v.poster];
            v.loop = false; v.crossOrigin = null; v.setAttribute('crossorigin', 'bogus');
            return a.join() + ' | ' + v.hasAttribute('loop') + ' ' + v.crossOrigin
            """, ",,true,use-credentials,none,320,320,https://example.test/p.png | false anonymous")
        check("var v = document.createElement('video'); v.setAttribute('muted', ''); return v.muted + ' ' + v.defaultMuted", "true true")
        check("""
            var v = document.createElement('video');
            return [v.canPlayType('video/mp4'), v.canPlayType('video/mp4; codecs="avc1.42E01E, mp4a.40.2"'),
                    v.canPlayType('video/webm'), v.canPlayType(''), v.canPlayType('audio/ogg; codecs=vorbis'),
                    v.canPlayType('video/mp4; codecs="vp9"')].map(function (s) { return '[' + s + ']'; }).join()
            """, "[maybe],[probably],[],[],[probably],[]")
        check("document.createElement('video').volume = 2", "D:IndexSizeError: The volume provided (2) is outside the range [0, 1].")
        check("document.createElement('video').volume = -0.5", "D:IndexSizeError: The volume provided (-0.5) is outside the range [0, 1].")
        check("document.createElement('video').currentTime = NaN; return 'no'", "TypeError: The provided value is non-finite")
        check("document.createElement('video').buffered.start(0)", "D:IndexSizeError: The index is not in the allowed range.")
        check("new HTMLMediaElement()", "TypeError: Illegal constructor")
        check("return document.createElement('div') instanceof HTMLMediaElement", "false")
        check("return typeof HTMLAudioElement + ' ' + typeof TimeRanges + ' ' + typeof MediaError", "function function function")
        check("""
            var v = document.createElement('video'), b = v.buffered;
            return (b !== v.buffered) + ' ' + Object.prototype.toString.call(b)
            """, "true [object TimeRanges]")
    }

    func testSeekableAndHostRanges() {
        check("globalThis.v = document.createElement('video'); v.src = 'x.mp4'; return ''", "")
        pump()
        let m = media()
        m.hostMetadata(duration: 12)
        check("var s = v.seekable; return s.length + ' ' + s.start(0) + ' ' + s.end(0)", "1 0 12")
        m.hostBuffered = [JustTimeRange(4, 6), JustTimeRange(0, 2), JustTimeRange(1, 3)]
        check("var b = v.buffered; return b.length + ' ' + b.start(0) + '-' + b.end(0) + ' ' + b.start(1) + '-' + b.end(1)",
              "2 0-3 4-6")
    }

    // MARK: Host independence

    func testCoreWithoutBindings() {
        let d = FakeNode.document()
        let el = d.el("video")
        el.attrs = [JustHostAttribute("src", "clip.mp4"), JustHostAttribute("autoplay", ""), JustHostAttribute("muted", "")]
        let fake = FakeMediaHost()
        let m = JustMediaElement(node: el, host: fake)
        m.baseURL = "https://core.test/dir/"
        var events: [String] = []
        let fire: (String, JustHostNode) -> Void = { t, _ in events.append(t) }
        m.noteConnected()
        m.drainTasks(fire)
        XCTAssertEqual(fake.calls, ["load https://core.test/dir/clip.mp4"])
        m.hostMetadata(duration: 5, videoWidth: 4, videoHeight: 3)
        m.hostReadiness(enough: true)
        m.hostTimeUpdate(1)
        m.hostEnded()
        m.drainTasks(fire)
        XCTAssertEqual(events, ["loadstart", "durationchange", "resize", "loadedmetadata", "loadeddata", "canplay",
                                "canplaythrough", "play", "playing", "timeupdate", "timeupdate", "pause", "ended"])
        XCTAssertEqual(m.readyState, JustMediaElement.haveEnoughData)
        XCTAssertTrue(m.ended)
        // Loop: the end seeks back to 0 instead of ending.
        el.attrs.append(JustHostAttribute("loop", ""))
        events = []
        XCTAssertEqual(m.play(), .pending)
        m.hostEnded()
        m.drainTasks(fire)
        XCTAssertEqual(events, ["seeking", "play", "playing", "seeking"])
        XCTAssertTrue(m.seeking)
        XCTAssertEqual(justMediaCanPlayType("audio/mpeg"), "maybe")
    }

    // MARK: Lifetime

    func testTeardownWithPendingWork() {
        check(logJS + """
            globalThis.v = document.createElement('video'); listen(v);
            v.src = 'a.mp4'; globalThis.p = v.play(); v.addEventListener('playing', function () { v.loop = true; });
            return ''
            """, "")
        // Tasks still queued and a pending promise at teardown: released without running.
        let pending = rt.pendingTaskCount
        XCTAssertGreaterThan(pending, 0)
    }

    func testWrapperSweepKeepsState() {
        check("var v = document.createElement('video'); document.body.appendChild(v); v.volume = 0.25; return ''", "")
        ctx.sweepDOMWrappers()
        check("return document.body.lastChild.volume", "0.25")
        pump()
    }
}
