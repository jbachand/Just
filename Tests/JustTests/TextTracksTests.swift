// TextTracksTests — TEXT-TRACKS (DOM/TextTracks.swift, Overlay/dom-text-tracks.idl): media textTracks /
// addTextTrack, TextTrack modes and cues, VTTCue defaults, VTTRegion, TrackEvent and HTMLTrackElement. Expected values
// are WKWebView's.

import XCTest
@testable import Just

final class TextTracksTests: XCTestCase {
    func testTracksAndCues() {
        let page = PageHarness()
        let r = page.check("""
            const v = document.createElement('video'), tr = v.addTextTrack('subtitles', 'L', 'en');
            const c = new VTTCue(0, 1, 'x'); tr.mode = 'hidden'; tr.addCue(c);
            const got = [String(tr), tr.kind, tr.label, tr.language, tr.mode, tr.cues.length, String(tr.cues), c.track === tr,
                String(v.textTracks), v.textTracks.length, v.textTracks[0] === tr, v.textTracks === v.textTracks,
                tr.cues === tr.cues, tr.activeCues.length];
            const t2 = v.addTextTrack('captions'); got.push(t2.mode, String(t2.cues)); t2.mode = 'bogus'; got.push(t2.mode);
            t2.mode = 'disabled'; got.push(t2.mode, t2.cues);
            let bad; try { v.addTextTrack('bogus'); bad = 'no throw'; } catch (e) { bad = e.constructor.name; } got.push(bad);
            const c2 = new VTTCue(0, 0.5, 'y'); c2.id = 'k'; tr.addCue(c2);
            got.push(tr.cues[1] === c2, tr.cues.getCueById('k') === c2); tr.removeCue(c2); got.push(tr.cues.length, c2.track);
            let nf; try { tr.removeCue(c2); nf = 'no throw'; } catch (e) { nf = e.name; } got.push(nf);
            JSON.stringify(got) === JSON.stringify(['[object TextTrack]', 'subtitles', 'L', 'en', 'hidden', 1, '[object TextTrackCueList]',
                true, '[object TextTrackList]', 1, true, true, true, 0, 'hidden', '[object TextTrackCueList]', 'hidden', 'disabled',
                null, 'TypeError', true, true, 1, null, 'NotFoundError']) || JSON.stringify(got)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }

    func testVTTCueRegionTrackElement() {
        let page = PageHarness()
        let r = page.check("""
            const c = new VTTCue(1, 2, 'hi');
            const got = [String(c), c.startTime, c.endTime, c.text, c.id, c.pauseOnExit, c.track, c.line, c.position, c.size,
                c.align, c.vertical, c.snapToLines, c.lineAlign, c.positionAlign, c.region, VTTCue.length, TextTrackCue.length,
                Object.getPrototypeOf(VTTCue.prototype) === TextTrackCue.prototype, c.getCueAsHTML().textContent];
            c.line = 3; c.position = 50; c.align = 'nope'; got.push(c.line, c.position, c.align);
            let e1; try { new VTTCue(1); e1 = 'no throw'; } catch (e) { e1 = e.constructor.name; } got.push(e1);
            let e2; try { c.size = 101; e2 = 'no throw'; } catch (e) { e2 = e.name; } got.push(e2);
            const g = new VTTRegion(); c.region = g; got.push(String(g), g.width, g.lines, g.scroll, c.region === g);
            const t = document.createElement('track');
            got.push(String(t), String(t.track), t.readyState, HTMLTrackElement.LOADED, t.kind, t.track === t.track);
            t.kind = 'chapters'; t.label = 'C'; got.push(t.track.kind, t.track.label); t.kind = 'zzz'; got.push(t.kind);
            const v = document.createElement('video'); v.appendChild(t); got.push(v.textTracks.length, v.textTracks[0] === t.track);
            const te = new TrackEvent('addtrack', {track: t.track}); got.push(String(te), te.track === t.track);
            JSON.stringify(got) === JSON.stringify(['[object VTTCue]', 1, 2, 'hi', '', false, null, 'auto', 'auto', 100, 'center', '',
                true, 'start', 'auto', null, 3, 3, true, 'hi', 3, 50, 'center', 'TypeError', 'IndexSizeError',
                '[object VTTRegion]', 100, 3, '', true, '[object HTMLTrackElement]', '[object TextTrack]', 0, 2, 'subtitles', true,
                'chapters', 'C', 'metadata', 1, true, '[object TrackEvent]', true]) || JSON.stringify(got)
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
