// CheckVisibilityTests — Element.checkVisibility (DOM/Impl/CheckVisibility.swift) over inline and UA styles (the
// page harness has no computed-style host).

import XCTest
@testable import Just

final class CheckVisibilityTests: XCTestCase {
    func testBoxesOpacityAndVisibility() {
        let page = PageHarness()
        let r = page.check("""
            const mk = (style, parent = document.body) => {
                const d = document.createElement('div'); if (style) d.setAttribute('style', style); parent.appendChild(d); return d;
            };
            const shown = mk(''), none = mk('display: none'), inNone = mk('', none), contents = mk('display: contents');
            const faded = mk('opacity: 0'), inFaded = mk('', faded), hidden = mk('visibility: hidden');
            const cv = mk('content-visibility: hidden'), inCv = mk('', cv);
            const detached = document.createElement('div');
            typeof Element.prototype.checkVisibility === 'function' && Element.prototype.checkVisibility.length === 0
                && shown.checkVisibility() && !none.checkVisibility() && !inNone.checkVisibility()
                && !contents.checkVisibility() && !detached.checkVisibility()
                && faded.checkVisibility() && !faded.checkVisibility({checkOpacity: true})
                && !inFaded.checkVisibility({opacityProperty: true})
                && hidden.checkVisibility() && !hidden.checkVisibility({checkVisibilityCSS: true})
                && !hidden.checkVisibility({visibilityProperty: true})
                && cv.checkVisibility() && !inCv.checkVisibility()
                && document.body.checkVisibility()
            """)
        XCTAssertTrue(r.ok, r.detail)
    }
}
