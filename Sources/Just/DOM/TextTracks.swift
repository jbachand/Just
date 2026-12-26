// DOM/TextTracks.swift — TEXT-TRACKS: HTML §4.8.11.11 text tracks (Overlay/dom-text-tracks.idl) with WebKit's
// members and defaults. `media.textTracks` is one TextTrackList per media element (its <track> children's tracks in
// tree order, then the tracks `addTextTrack` made); a TextTrack keeps its cues sorted by start then end time
// (`cues` / `activeCues` are null while the mode is "disabled"); VTTCue has WebKit's defaults (line / position
// "auto", size 100, align "center", snapToLines true). No WebVTT file is fetched and nothing is rendered: a <track>
// stays readyState NONE and `activeCues` is empty. The lists and tracks live with the page (rooted wrappers, released
// at teardown). `JUST_TEXT_TRACKS_LEGACY=1` = none of these interfaces or members.

import Foundation

nonisolated let justTextTracksLegacy = ProcessInfo.processInfo.environment["JUST_TEXT_TRACKS_LEGACY"] == "1"
nonisolated let justTextTrackInterfaceNames: [String] = [
    "TextTrackList", "TextTrack", "TextTrackCueList", "TextTrackCue", "VTTCue", "VTTRegion", "TrackEvent", "HTMLTrackElement",
]

/// Page-wide text track state: the media elements' lists and the <track> elements' tracks (rooted wrappers).
nonisolated final class JustTextTrackState {
    var lists: [ObjectIdentifier: JustTextTrackListImpl] = [:]
    var trackElementTracks: [ObjectIdentifier: JustTextTrackImpl] = [:]

    func release(_ h: JustHeapPtr) {
        let l = lists, t = trackElementTracks
        lists = [:]; trackElementTracks = [:]
        for list in l.values { list.media = nil; list.unroot(h) }
        for track in t.values { track.element = nil; track.unroot(h) }
    }
}

nonisolated final class JustTextTrackListImpl: JustEventTargetImpl {
    weak var media: JustHostNode?
    /// Tracks added by addTextTrack (owned wrappers).
    var added: [JustValue] = []
    init(media: JustHostNode) { self.media = media }

    override func release(_ h: JustHeapPtr) {
        for v in added { justFree(h, v) }
        added = []
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        for v in added { justVisitValue(visit, ctx, v) }
    }

    /// The list's tracks (owned): <track> children in tree order, then the added ones.
    func tracks(_ h: JustHeapPtr) -> [JustValue] {
        var out: [JustValue] = []
        if let media {
            for child in justDOMChildren(media) where child.justKind == .element && justDOMHTMLTag(child) == "track" {
                let v = justTrackElementTrack(h, child)
                if v.isObj { out.append(v) }
            }
        }
        out.append(contentsOf: added.map { justDupped($0) })
        return out
    }
}

nonisolated final class JustTextTrackImpl: JustEventTargetImpl {
    var kind = 0                       // index in justIDLEnum_TextTrackKind
    var label = "", language = "", id = ""
    var mode = 0                       // index in justIDLEnum_TextTrackMode (0 = disabled)
    weak var element: JustHostNode?    // the <track> element whose track this is
    var cues: [JustValue] = []         // owned VTTCue / TextTrackCue wrappers, sorted
    var cueList: JustValue = .undefined   // the TextTrackCueList (owned, made on first use)
    var activeList: JustValue = .undefined

    override func release(_ h: JustHeapPtr) {
        for v in cues { justFree(h, v) }
        cues = []
        justFree(h, cueList); cueList = .undefined
        justFree(h, activeList); activeList = .undefined
        super.release(h)
    }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        for v in cues { justVisitValue(visit, ctx, v) }
        justVisitValue(visit, ctx, cueList)
        justVisitValue(visit, ctx, activeList)
    }
}

nonisolated final class JustTextTrackCueListImpl: JustWrapperImpl {
    weak var track: JustTextTrackImpl?
    let active: Bool
    init(track: JustTextTrackImpl, active: Bool) { self.track = track; self.active = active }
    var items: [JustValue] { active ? [] : (track?.cues ?? []) }
}

nonisolated class JustTextTrackCueImpl: JustEventTargetImpl {
    weak var track: JustTextTrackImpl?
    final var id = ""
    final var startTime = 0.0, endTime = 0.0
    final var pauseOnExit = false
}

nonisolated final class JustVTTCueImpl: JustTextTrackCueImpl {
    var text = ""
    var region: JustValue = .null
    var vertical = 0, lineAlign = 0, positionAlign = 3, align = 1
    var snapToLines = true
    var line: Double? = nil            // nil = "auto"
    var position: Double? = nil        // nil = "auto"
    var size = 100.0

    override func release(_ h: JustHeapPtr) { justFree(h, region); region = .null; super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, region)
    }
}

nonisolated final class JustVTTRegionImpl: JustWrapperImpl {
    var id = ""
    var width = 100.0
    var lines: UInt32 = 3
    var regionAnchorX = 0.0, regionAnchorY = 100.0, viewportAnchorX = 0.0, viewportAnchorY = 100.0
    var scroll = 0
}

nonisolated final class JustTrackEventImpl: JustEventImpl {
    var track: JustValue = .null
    override func release(_ h: JustHeapPtr) { justFree(h, track); track = .null; super.release(h) }
    override func trace(_ visit: JustVisitFn, _ ctx: UnsafeMutableRawPointer) {
        super.trace(visit, ctx)
        justVisitValue(visit, ctx, track)
    }
}

nonisolated private func justTextTrackState(_ h: JustHeapPtr) -> JustTextTrackState {
    let page = justDOMPage(h)
    if let s = page.textTracks { return s }
    let s = JustTextTrackState()
    page.textTracks = s
    return s
}

// MARK: - HTMLTrackElement

nonisolated private func justTrackKindIndex(_ el: JustHostNode) -> Int {
    let raw = justDOMAttrByNS(el, nil, "kind")?.value.lowercased()
    guard let raw else { return 0 }                                 // missing: subtitles
    return justIDLEnum_TextTrackKind.firstIndex(where: { $0.description == raw }).flatMap { $0 < 5 ? $0 : nil } ?? 4   // invalid: metadata
}

/// The TextTrack of a <track> element (owned), made on first use.
nonisolated func justTrackElementTrack(_ h: JustHeapPtr, _ el: JustHostNode) -> JustValue {
    let st = justTextTrackState(h)
    let key = ObjectIdentifier(el)
    if let t = st.trackElementTracks[key], t.element === el, t.obj != nil { return t.value() }
    let t = JustTextTrackImpl()
    t.element = el
    let v = justImplNewWrapper(h, "TextTrack", t)
    if v.isObj { t.root(h); st.trackElementTracks[key] = t }
    return v
}

nonisolated func justImpl_HTMLTrackElement_get_readyState(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt16 { 0 }
nonisolated func justImpl_HTMLTrackElement_get_track(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justTrackElementTrack(h, justDOMN(o))
}

// MARK: - HTMLMediaElement

nonisolated func justImpl_HTMLMediaElement_get_textTracks(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let st = justTextTrackState(h)
    let media = justDOMN(o)
    let key = ObjectIdentifier(media)
    if let l = st.lists[key], l.media === media, l.obj != nil { return l.value() }
    let l = JustTextTrackListImpl(media: media)
    let v = justImplNewWrapper(h, "TextTrackList", l)
    if v.isObj { l.root(h); st.lists[key] = l }
    return v
}

nonisolated func justImpl_HTMLMediaElement_addTextTrack(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ kind: Int,
                                                        _ label: JustValue, _ language: JustValue) -> JustValue {
    let list = justImpl_HTMLMediaElement_get_textTracks(h, o)
    guard list.isObj else { return list }
    defer { justFree(h, list) }
    let t = JustTextTrackImpl()
    t.kind = kind
    t.label = justDOMStr(h, label)
    t.language = justDOMStr(h, language)
    t.mode = 1                                                      // HTML: a script-created track starts "hidden"
    let v = justImplNewWrapper(h, "TextTrack", t)
    guard v.isObj else { return v }
    let l = justImplOf(list.objPtr, JustTextTrackListImpl.self)
    l.added.append(justDupped(v))
    if justTextTracksDebug { print("[JustTextTracks] addTextTrack kind=\(justIDLEnum_TextTrackKind[kind]) tracks=\(l.added.count)") }
    return v
}

nonisolated let justTextTracksDebug = ProcessInfo.processInfo.environment["JUST_TEXT_TRACKS_DEBUG"] == "1"

// MARK: - TextTrackList

@inline(__always) nonisolated private func tlist(_ o: UnsafeMutablePointer<JustObject>) -> JustTextTrackListImpl {
    justImplOf(o, JustTextTrackListImpl.self)
}
nonisolated private func justTextTrackListItem(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue? {
    let all = tlist(o).tracks(h)
    var out: JustValue? = nil
    for (k, v) in all.enumerated() { if k == Int(i) { out = v } else { justFree(h, v) } }
    return out
}
nonisolated func justImpl_TextTrackList_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    let all = tlist(o).tracks(h)
    for v in all { justFree(h, v) }
    return UInt32(all.count)
}
nonisolated func justImpl_TextTrackList_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    justTextTrackListItem(h, o, i) ?? .null
}
nonisolated func justImpl_TextTrackList_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    justTextTrackListItem(h, o, i) ?? .uninitialized
}
nonisolated func justImpl_TextTrackList_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 {
    justImpl_TextTrackList_get_length(h, o)
}
nonisolated func justImpl_TextTrackList_getTrackById(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ id: JustValue) -> JustValue {
    let want = justDOMStr(h, id)
    var found: JustValue = .null
    for v in tlist(o).tracks(h) {
        if found.isNull, justTextTrackId(justImplOf(v.objPtr, JustTextTrackImpl.self)) == want { found = v } else { justFree(h, v) }
    }
    return found
}
nonisolated func justImpl_TextTrackList_get_onchange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, tlist(o), "change") }
nonisolated func justImpl_TextTrackList_set_onchange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, tlist(o), "change", v) }
nonisolated func justImpl_TextTrackList_get_onaddtrack(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, tlist(o), "addtrack") }
nonisolated func justImpl_TextTrackList_set_onaddtrack(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, tlist(o), "addtrack", v) }
nonisolated func justImpl_TextTrackList_get_onremovetrack(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, tlist(o), "removetrack") }
nonisolated func justImpl_TextTrackList_set_onremovetrack(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, tlist(o), "removetrack", v) }

// MARK: - TextTrack

@inline(__always) nonisolated private func track(_ o: UnsafeMutablePointer<JustObject>) -> JustTextTrackImpl {
    justImplOf(o, JustTextTrackImpl.self)
}
nonisolated private func justTextTrackId(_ t: JustTextTrackImpl) -> String {
    if let el = t.element { return justDOMAttrByNS(el, nil, "id")?.value ?? "" }
    return t.id
}
nonisolated func justImpl_TextTrack_get_id(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, justTextTrackId(track(o))) }
nonisolated func justImpl_TextTrack_get_kind(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let t = track(o)
    return justNewStringASCII(h, justIDLEnum_TextTrackKind[t.element.map(justTrackKindIndex) ?? t.kind])
}
nonisolated func justImpl_TextTrack_get_label(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let t = track(o)
    return justNewString(h, t.element.map { justDOMAttrByNS($0, nil, "label")?.value ?? "" } ?? t.label)
}
nonisolated func justImpl_TextTrack_get_language(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    let t = track(o)
    return justNewString(h, t.element.map { justDOMAttrByNS($0, nil, "srclang")?.value ?? "" } ?? t.language)
}
nonisolated func justImpl_TextTrack_get_inBandMetadataTrackDispatchType(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, "") }
nonisolated func justImpl_TextTrack_get_mode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justNewStringASCII(h, justIDLEnum_TextTrackMode[track(o).mode])
}
nonisolated func justImpl_TextTrack_set_mode(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ mode: Int) { track(o).mode = mode }

nonisolated private func justTextTrackCueListValue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, active: Bool) -> JustValue {
    let t = track(o)
    guard t.mode != 0 else { return .null }
    let slot = active ? t.activeList : t.cueList
    if slot.isObj { return justDupped(slot) }
    let v = justImplNewWrapper(h, "TextTrackCueList", JustTextTrackCueListImpl(track: t, active: active))
    guard v.isObj else { return v }
    if active { t.activeList = justDupped(v) } else { t.cueList = justDupped(v) }
    return v
}
nonisolated func justImpl_TextTrack_get_cues(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justTextTrackCueListValue(h, o, active: false) }
nonisolated func justImpl_TextTrack_get_activeCues(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justTextTrackCueListValue(h, o, active: true) }
nonisolated func justImpl_TextTrack_get_sourceBuffer(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { .null }

nonisolated func justImpl_TextTrack_addCue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ cue: UnsafeMutablePointer<JustObject>) {
    let t = track(o)
    let c = justImplOf(cue, JustTextTrackCueImpl.self)
    if let old = c.track {
        if old === t { return }
        justTextTrackRemove(h, old, cue)
    }
    c.track = t
    let v = justDupped(JustValue.obj(cue))
    let i = t.cues.firstIndex { other in
        let x = justImplOf(other.objPtr, JustTextTrackCueImpl.self)
        return x.startTime > c.startTime || (x.startTime == c.startTime && x.endTime < c.endTime)
    } ?? t.cues.count
    t.cues.insert(v, at: i)
}
nonisolated private func justTextTrackRemove(_ h: JustHeapPtr, _ t: JustTextTrackImpl, _ cue: UnsafeMutablePointer<JustObject>) {
    guard let i = t.cues.firstIndex(where: { $0.isObj && $0.objPtr == cue }) else { return }
    let v = t.cues.remove(at: i)
    justImplOf(cue, JustTextTrackCueImpl.self).track = nil
    justFree(h, v)
}
nonisolated func justImpl_TextTrack_removeCue(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ cue: UnsafeMutablePointer<JustObject>) {
    let t = track(o)
    guard justImplOf(cue, JustTextTrackCueImpl.self).track === t else {
        justThrowDOMException(h, "NotFoundError", "The object can not be found here.")
        return
    }
    justTextTrackRemove(h, t, cue)
}
nonisolated func justImpl_TextTrack_get_oncuechange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, track(o), "cuechange") }
nonisolated func justImpl_TextTrack_set_oncuechange(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, track(o), "cuechange", v) }

// MARK: - TextTrackCueList

@inline(__always) nonisolated private func cueList(_ o: UnsafeMutablePointer<JustObject>) -> JustTextTrackCueListImpl {
    justImplOf(o, JustTextTrackCueListImpl.self)
}
nonisolated func justImpl_TextTrackCueList_get_length(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(cueList(o).items.count) }
nonisolated func justImpl_TextTrackCueList_item(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let items = cueList(o).items
    return Int(i) < items.count ? justDupped(items[Int(i)]) : .null
}
nonisolated func justImpl_TextTrackCueList_indexedGet(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ i: UInt32) -> JustValue {
    let items = cueList(o).items
    return Int(i) < items.count ? justDupped(items[Int(i)]) : .uninitialized
}
nonisolated func justImpl_TextTrackCueList_indexedLength(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { UInt32(cueList(o).items.count) }
nonisolated func justImpl_TextTrackCueList_getCueById(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ id: JustValue) -> JustValue {
    let want = justDOMStr(h, id)
    guard !want.isEmpty, let v = cueList(o).items.first(where: { justImplOf($0.objPtr, JustTextTrackCueImpl.self).id == want }) else { return .null }
    return justDupped(v)
}

// MARK: - TextTrackCue

@inline(__always) nonisolated private func cue(_ o: UnsafeMutablePointer<JustObject>) -> JustTextTrackCueImpl {
    justImplOf(o, JustTextTrackCueImpl.self)
}
nonisolated func justImpl_TextTrackCue_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ start: Double, _ end: Double,
                                                   _ node: UnsafeMutablePointer<JustObject>) -> JustValue {
    let c = JustTextTrackCueImpl()
    c.startTime = start; c.endTime = end
    return justImplNewWrapper(h, "TextTrackCue", c, newTarget: newTarget)
}
nonisolated func justImpl_TextTrackCue_get_track(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { cue(o).track?.value() ?? .null }
nonisolated func justImpl_TextTrackCue_get_id(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, cue(o).id) }
nonisolated func justImpl_TextTrackCue_set_id(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { cue(o).id = justDOMStr(h, v) }
nonisolated func justImpl_TextTrackCue_get_startTime(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { cue(o).startTime }
nonisolated func justImpl_TextTrackCue_set_startTime(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) { cue(o).startTime = v }
nonisolated func justImpl_TextTrackCue_get_endTime(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { cue(o).endTime }
nonisolated func justImpl_TextTrackCue_set_endTime(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) { cue(o).endTime = v }
nonisolated func justImpl_TextTrackCue_get_pauseOnExit(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { cue(o).pauseOnExit }
nonisolated func justImpl_TextTrackCue_set_pauseOnExit(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) { cue(o).pauseOnExit = v }
nonisolated func justImpl_TextTrackCue_get_onenter(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, cue(o), "enter") }
nonisolated func justImpl_TextTrackCue_set_onenter(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, cue(o), "enter", v) }
nonisolated func justImpl_TextTrackCue_get_onexit(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justEventHandlerGet(h, cue(o), "exit") }
nonisolated func justImpl_TextTrackCue_set_onexit(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { justEventHandlerSet(h, cue(o), "exit", v) }

/// The cue's text as a fragment of one text node (WebVTT cue markup is not parsed).
nonisolated private func justCueFragment(_ h: JustHeapPtr, _ text: String) -> JustValue {
    guard let doc = justDOMPage(h).document, let f = doc.justCreateFragment() else { return .null }
    if !text.isEmpty, let t = doc.justCreateText(text) { justDOMAppend(h, t, to: f) }
    return justDOMWrap(h, f)
}
nonisolated func justImpl_TextTrackCue_getCueAsHTML(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justCueFragment(h, (cue(o) as? JustVTTCueImpl)?.text ?? "")
}

// MARK: - VTTCue

@inline(__always) nonisolated private func vtt(_ o: UnsafeMutablePointer<JustObject>) -> JustVTTCueImpl {
    justImplOf(o, JustVTTCueImpl.self)
}
nonisolated func justImpl_VTTCue_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ start: Double, _ end: Double,
                                             _ text: JustValue) -> JustValue {
    let c = JustVTTCueImpl()
    c.startTime = start; c.endTime = end
    c.text = justDOMStr(h, text)
    return justImplNewWrapper(h, "VTTCue", c, newTarget: newTarget)
}
nonisolated func justImpl_VTTCue_get_region(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justDupped(vtt(o).region) }
nonisolated func justImpl_VTTCue_set_region(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    guard v.isNull || justImplIfIs(h, v, "VTTRegion", JustVTTRegionImpl.self) != nil else {
        _ = justThrow(h, .typeError, "The provided value is not of type 'VTTRegion'")
        return
    }
    let c = vtt(o)
    justEventSlotSet(h, &c.region, justDupped(v))
}
nonisolated func justImpl_VTTCue_get_vertical(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, justIDLEnum_DirectionSetting[vtt(o).vertical]) }
nonisolated func justImpl_VTTCue_set_vertical(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Int) { vtt(o).vertical = v }
nonisolated func justImpl_VTTCue_get_snapToLines(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Bool { vtt(o).snapToLines }
nonisolated func justImpl_VTTCue_set_snapToLines(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Bool) { vtt(o).snapToLines = v }

/// `(double or AutoKeyword)`: "auto" -> nil; a number (finite) as is; anything else throws.
nonisolated private func justVTTAutoOrNumber(_ h: JustHeapPtr, _ v: JustValue, _ name: String) -> Double?? {
    if v.isString {
        if justDOMStr(h, v) == "auto" { return .some(nil) }
    }
    let n = justToNumber(h, v)
    guard let n, n.isFinite else {
        _ = justThrow(h, .typeError, "The provided value is non-finite")
        return nil
    }
    return .some(n)
}
nonisolated func justImpl_VTTCue_get_line(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    vtt(o).line.map { JustValue.double($0) } ?? justNewStringASCII(h, "auto")
}
nonisolated func justImpl_VTTCue_set_line(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    if let r = justVTTAutoOrNumber(h, v, "line") { vtt(o).line = r }
}
nonisolated func justImpl_VTTCue_get_lineAlign(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, justIDLEnum_LineAlignSetting[vtt(o).lineAlign]) }
nonisolated func justImpl_VTTCue_set_lineAlign(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Int) { vtt(o).lineAlign = v }
nonisolated func justImpl_VTTCue_get_position(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    vtt(o).position.map { JustValue.double($0) } ?? justNewStringASCII(h, "auto")
}
nonisolated func justImpl_VTTCue_set_position(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) {
    guard let r = justVTTAutoOrNumber(h, v, "position") else { return }
    if let p = r, p < 0 || p > 100 {
        justThrowDOMException(h, "IndexSizeError", "The index is not in the allowed range.")
        return
    }
    vtt(o).position = r
}
nonisolated func justImpl_VTTCue_get_positionAlign(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, justIDLEnum_PositionAlignSetting[vtt(o).positionAlign]) }
nonisolated func justImpl_VTTCue_set_positionAlign(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Int) { vtt(o).positionAlign = v }
nonisolated func justImpl_VTTCue_get_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { vtt(o).size }
nonisolated func justImpl_VTTCue_set_size(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) {
    guard v >= 0, v <= 100 else { justThrowDOMException(h, "IndexSizeError", "The index is not in the allowed range."); return }
    vtt(o).size = v
}
nonisolated func justImpl_VTTCue_get_align(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, justIDLEnum_AlignSetting[vtt(o).align]) }
nonisolated func justImpl_VTTCue_set_align(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Int) { vtt(o).align = v }
nonisolated func justImpl_VTTCue_get_text(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, vtt(o).text) }
nonisolated func justImpl_VTTCue_set_text(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { vtt(o).text = justDOMStr(h, v) }
nonisolated func justImpl_VTTCue_getCueAsHTML(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justCueFragment(h, vtt(o).text) }

// MARK: - VTTRegion

@inline(__always) nonisolated private func region(_ o: UnsafeMutablePointer<JustObject>) -> JustVTTRegionImpl {
    justImplOf(o, JustVTTRegionImpl.self)
}
nonisolated private func justVTTPercent(_ h: JustHeapPtr, _ v: Double) -> Bool {
    guard v >= 0, v <= 100 else { justThrowDOMException(h, "IndexSizeError", "The index is not in the allowed range."); return false }
    return true
}
nonisolated func justImpl_VTTRegion_constructor(_ h: JustHeapPtr, _ newTarget: JustValue) -> JustValue {
    justImplNewWrapper(h, "VTTRegion", JustVTTRegionImpl(), newTarget: newTarget)
}
nonisolated func justImpl_VTTRegion_get_id(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewString(h, region(o).id) }
nonisolated func justImpl_VTTRegion_set_id(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: JustValue) { region(o).id = justDOMStr(h, v) }
nonisolated func justImpl_VTTRegion_get_width(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { region(o).width }
nonisolated func justImpl_VTTRegion_set_width(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) { if justVTTPercent(h, v) { region(o).width = v } }
nonisolated func justImpl_VTTRegion_get_lines(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> UInt32 { region(o).lines }
nonisolated func justImpl_VTTRegion_set_lines(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: UInt32) { region(o).lines = v }
nonisolated func justImpl_VTTRegion_get_regionAnchorX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { region(o).regionAnchorX }
nonisolated func justImpl_VTTRegion_set_regionAnchorX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) { if justVTTPercent(h, v) { region(o).regionAnchorX = v } }
nonisolated func justImpl_VTTRegion_get_regionAnchorY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { region(o).regionAnchorY }
nonisolated func justImpl_VTTRegion_set_regionAnchorY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) { if justVTTPercent(h, v) { region(o).regionAnchorY = v } }
nonisolated func justImpl_VTTRegion_get_viewportAnchorX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { region(o).viewportAnchorX }
nonisolated func justImpl_VTTRegion_set_viewportAnchorX(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) { if justVTTPercent(h, v) { region(o).viewportAnchorX = v } }
nonisolated func justImpl_VTTRegion_get_viewportAnchorY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> Double { region(o).viewportAnchorY }
nonisolated func justImpl_VTTRegion_set_viewportAnchorY(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Double) { if justVTTPercent(h, v) { region(o).viewportAnchorY = v } }
nonisolated func justImpl_VTTRegion_get_scroll(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue { justNewStringASCII(h, justIDLEnum_ScrollSetting[region(o).scroll]) }
nonisolated func justImpl_VTTRegion_set_scroll(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>, _ v: Int) { region(o).scroll = v }

// MARK: - TrackEvent

nonisolated func justImpl_TrackEvent_constructor(_ h: JustHeapPtr, _ newTarget: JustValue, _ type: JustValue,
                                                 _ d: JustIDLDict_TrackEventInit) -> JustValue {
    let e = JustTrackEventImpl()
    justEventInit(h, e, type: type, bubbles: d.bubbles, cancelable: d.cancelable, composed: d.composed, trusted: false)
    e.track = d.track.isUndefined ? .null : justDupped(d.track)
    return justImplNewWrapper(h, "TrackEvent", e, newTarget: newTarget)
}
nonisolated func justImpl_TrackEvent_get_track(_ h: JustHeapPtr, _ o: UnsafeMutablePointer<JustObject>) -> JustValue {
    justDupped(justImplOf(o, JustTrackEventImpl.self).track)
}
