// GeometryTests (DOM-11): the dense geometry store. Ports DOMGeometryTests (layout-rect store,
// getBoundingClientRect, offset*/client*/scroll*, offsetParent, scrollTop/Left, root scroll, scrollIntoView
// requests) against the arena instead of the JS bridge.

import XCTest
@testable import Just

final class GeometryTests: XCTestCase {
    private struct Fx {
        let arena: JustArena, geo: JustGeometry, st: JustInlineStyleStore
        let doc, html, body, outer, inner, leaf, late: JustNodeRef
    }

    /// html/body 390x2000; #outer (10,100) 300x500 position:relative; #inner (20,120) 200x900; #leaf (30,130) 50x20;
    /// #late has no rect, inline width/height only.
    private func fixture() -> Fx {
        let arena = JustArena.create(sink: JustSimpleAtomSink())
        let st = JustInlineStyleStore(arena: arena)
        let geo = JustGeometry.create(arena: arena)
        let doc = arena.createDocument()
        func el(_ tag: String, _ parent: JustNodeRef, id: String? = nil) -> JustNodeRef {
            let e = arena.createElement(tag: arena.atom(tag), ownerDocument: doc)
            if let id { let s = arena.string(id); arena.setAttr(e, name: arena.wk.id, value: s); s.release() }
            arena.appendChild(parent, e); e.release(); return e
        }
        let html = el("html", doc), body = el("body", html)
        let outer = el("div", body, id: "outer"), inner = el("div", outer, id: "inner"), leaf = el("span", inner, id: "leaf")
        let late = el("p", body, id: "late")
        st.setProperty(outer, "position", "relative")
        st.setProperty(late, "width", "120px"); st.setProperty(late, "height", "30px")
        geo.setViewport(width: 390, height: 844)
        geo.beginLayout()
        geo.setRect(html, JustRect(x: 0, y: 0, width: 390, height: 2000))
        geo.setRect(body, JustRect(x: 0, y: 0, width: 390, height: 2000))
        geo.setRect(outer, JustRect(x: 10, y: 100, width: 300, height: 500))
        geo.setRect(inner, JustRect(x: 20, y: 120, width: 200, height: 900))
        geo.setRect(leaf, JustRect(x: 30, y: 130, width: 50, height: 20))
        return Fx(arena: arena, geo: geo, st: st, doc: doc, html: html, body: body, outer: outer, inner: inner, leaf: leaf, late: late)
    }

    func testBoundingClientRectUsesLayoutRectsAndScrollOffset() {
        let f = fixture()
        XCTAssertEqual(f.geo.boundingClientRect(f.outer), JustRect(x: 10, y: 100, width: 300, height: 500))
        f.geo.setRootScroll(x: 0, y: 50)
        let r = f.geo.boundingClientRect(f.outer)
        XCTAssertEqual([r.y, r.maxY, r.x], [50, 550, 10])
        XCTAssertEqual(f.geo.clientRectCount, 1)
    }

    func testOffsetClientScrollMetrics() {
        let f = fixture(), g = f.geo
        XCTAssertEqual([g.offsetWidth(f.outer), g.offsetHeight(f.outer), g.clientWidth(f.outer), g.clientHeight(f.outer), g.clientTop(f.outer)],
                       [300, 500, 300, 500, 0])
        // #inner (120 + 900 = 1020) overflows #outer (100 + 500): extent from outer's origin = 920
        XCTAssertEqual(g.scrollHeight(f.outer), 920)
        XCTAssertEqual(g.scrollWidth(f.outer), 300)
        XCTAssertGreaterThan(g.scrollHeight(f.outer), g.clientHeight(f.outer))
        // the document element reports the viewport; body its rect
        XCTAssertEqual([g.clientWidth(f.html), g.clientHeight(f.html), g.scrollHeight(f.html), g.clientHeight(f.body)], [390, 844, 2000, 2000])
        // rounding like `long`
        g.setRect(f.leaf, JustRect(x: 0, y: 0, width: 10.5, height: 10.4))
        XCTAssertEqual([g.offsetWidth(f.leaf), g.offsetHeight(f.leaf)], [11, 10])
    }

    func testOffsetParentAndOffsetTopLeft() {
        let f = fixture(), g = f.geo, st = f.st
        XCTAssertEqual(g.offsetParent(f.inner, style: st), f.outer)
        XCTAssertEqual(g.offsetParent(f.leaf, style: st), f.outer)
        XCTAssertEqual([g.offsetTop(f.inner, style: st), g.offsetLeft(f.inner, style: st), g.offsetTop(f.leaf, style: st), g.offsetLeft(f.leaf, style: st)],
                       [20, 10, 30, 20])
        XCTAssertEqual(g.offsetParent(f.outer, style: st), f.body)
        XCTAssertEqual(g.offsetTop(f.outer, style: st), 100)
        XCTAssertNil(g.offsetParent(f.body, style: st)); XCTAssertNil(g.offsetParent(f.html, style: st))
        // host-pushed position beats the inline declaration; fixed has no offsetParent
        g.setPosition(f.inner, JustPositionKind.absolute)
        XCTAssertEqual(g.offsetParent(f.leaf, style: st), f.inner)
        g.setPosition(f.leaf, JustPositionKind.fixed)
        XCTAssertNil(g.offsetParent(f.leaf, style: st))
        g.setPosition(f.outer, JustPositionKind.static)
        XCTAssertEqual(g.offsetParent(f.inner, style: st), f.body)
        // detached: null offsetParent, zero metrics
        let d = f.arena.createElement(tag: f.arena.atom("div"), ownerDocument: f.doc)
        XCTAssertNil(g.offsetParent(d, style: st))
        XCTAssertEqual(g.offsetWidth(d, style: st), 0)
        XCTAssertEqual(g.boundingClientRect(d, style: st), .zero)
        d.release()
        // an ancestor without a rect does not qualify
        g.setPosition(f.outer, JustPositionKind.relative); g.clearRect(f.outer)
        XCTAssertEqual(g.offsetParent(f.inner, style: st), f.body)
    }

    func testNoRectFallsBackToInlineStyleThenIncrementalSetRect() {
        let f = fixture(), g = f.geo, st = f.st
        XCTAssertEqual(g.offsetWidth(f.late, style: st), 120)
        XCTAssertEqual(g.boundingClientRect(f.late, style: st).height, 30)
        XCTAssertEqual(g.offsetTop(f.late, style: st), 0)
        XCTAssertEqual(g.offsetWidth(f.late), 0, "no fallback store: zeros")
        g.setRect(f.late, JustRect(x: 0, y: 600, width: 50, height: 60))
        XCTAssertEqual([g.offsetWidth(f.late), g.offsetHeight(f.late), g.offsetTop(f.late, style: st)], [50, 60, 600])
        XCTAssertEqual(g.scrollHeight(f.html), 2000)
        g.setRect(f.late, JustRect(x: 0, y: 2500, width: 50, height: 60))
        XCTAssertEqual(g.scrollHeight(f.html), 2560, "cache invalidated by the rect change")
        // tree mutation invalidates the cache too
        let extra = f.arena.createElement(tag: f.arena.atom("i"), ownerDocument: f.doc)
        g.setRect(extra, JustRect(x: 0, y: 3000, width: 1, height: 1))
        f.arena.appendChild(f.body, extra); extra.release()
        XCTAssertEqual(g.scrollHeight(f.html), 3001)
    }

    func testBeginLayoutInvalidatesAllRects() {
        let f = fixture(), g = f.geo
        XCTAssertNotNil(g.rect(f.leaf))
        g.beginLayout()
        XCTAssertNil(g.rect(f.leaf)); XCTAssertEqual(g.offsetWidth(f.outer), 0)
        g.setRect(f.leaf, JustRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(g.rect(f.leaf), JustRect(x: 1, y: 2, width: 3, height: 4))
    }

    func testScrollTopLeftStoredPerNode() {
        let f = fixture(), g = f.geo
        XCTAssertEqual(g.scrollTop(f.inner), 0)
        XCTAssertTrue(g.setScrollTop(f.inner, 40)); XCTAssertTrue(g.setScrollLeft(f.inner, 7))
        XCTAssertFalse(g.setScrollTop(f.inner, 40), "no change, no notification")
        XCTAssertEqual([g.scrollTop(f.inner), g.scrollLeft(f.inner), g.scrollTop(f.outer)], [40, 7, 0])
        // scrollTo({top:100,left:5}) = absolute; scrollBy(0,25)
        g.setScroll(f.inner, x: 5, y: 100); XCTAssertEqual(g.scrollTop(f.inner), 100)
        XCTAssertTrue(g.scrollBy(f.inner, dx: 0, dy: 25))
        XCTAssertEqual([g.scrollTop(f.inner), g.scrollLeft(f.inner)], [125, 5])
        // negatives and non-finite clamp to 0
        g.setScrollTop(f.inner, -10); XCTAssertEqual(g.scrollTop(f.inner), 0)
        g.setScrollTop(f.inner, .nan); XCTAssertEqual(g.scrollTop(f.inner), 0)
    }

    func testRootScrollSharedByWindowAndDocumentElement() {
        let f = fixture(), g = f.geo
        XCTAssertTrue(g.rootScroll == (0, 0))
        g.setRootScroll(x: 3, y: 120)
        XCTAssertEqual([g.scrollTop(f.html), g.scrollLeft(f.html)], [120, 3])
        g.setScrollTop(f.html, 200)
        XCTAssertTrue(g.rootScroll == (3, 200))
        g.setRootScroll(x: 0, y: 75); XCTAssertEqual(g.scrollTop(f.html), 75)
        XCTAssertEqual(g.boundingClientRect(f.outer).y, 25)
        g.setRootScroll(x: 0, y: 200); XCTAssertEqual(g.boundingClientRect(f.outer).y, -100)
    }

    func testScrollIntoViewRequestsQueue() {
        let f = fixture(), g = f.geo
        g.requestScrollIntoView(f.leaf); g.requestScrollIntoView(f.outer)
        let ids = g.drainScrollIntoViewRequests()
        XCTAssertEqual(ids, [f.leaf.id, f.outer.id])
        XCTAssertEqual(g.drainScrollIntoViewRequests(), [])
        XCTAssertEqual(f.arena.node(ids[0]), f.leaf)
    }

    func testSlotReuseDoesNotLeakGeometryOrScroll() {
        let f = fixture(), g = f.geo
        let e = f.arena.createElement(tag: f.arena.atom("div"), ownerDocument: f.doc)
        let idx = e.p.pointee.index
        g.setRect(e, JustRect(x: 1, y: 1, width: 9, height: 9)); g.setScroll(e, x: 4, y: 5)
        e.release()                                                  // freed (never attached)
        let e2 = f.arena.createElement(tag: f.arena.atom("div"), ownerDocument: f.doc)
        XCTAssertEqual(e2.p.pointee.index, idx, "LIFO free list reuses the slot")
        XCTAssertNil(g.rect(e2)); XCTAssertEqual(g.scrollTop(e2), 0); XCTAssertEqual(g.offsetWidth(e2), 0)
        e2.release()
    }

    func testDenseGrowthAndBytes() {
        let arena = JustArena.create(sink: JustSimpleAtomSink())
        let g = JustGeometry.create(arena: arena)
        let doc = arena.createDocument()
        let tag = arena.atom("li")
        var nodes: [JustNodeRef] = []
        for i in 0..<5000 {
            let e = arena.createElement(tag: tag, ownerDocument: doc); arena.appendChild(doc, e); e.release()
            g.setRect(e, JustRect(x: Double(i), y: 0, width: 1, height: 1)); nodes.append(e)
        }
        for (i, n) in nodes.enumerated() where i % 499 == 0 { XCTAssertEqual(g.rect(n)?.x, Double(i)) }
        print("DOM-11 bytes: JustGeoRecord=\(MemoryLayout<JustGeoRecord>.stride) store(5000 nodes)=\(g.bytes)")
        XCTAssertEqual(MemoryLayout<JustGeoRecord>.stride, 88)
        g.destroy()
    }
}
