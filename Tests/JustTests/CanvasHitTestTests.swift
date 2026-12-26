// CanvasHitTestTests — CanvasRenderingContext2D.isPointInPath / isPointInStroke (DOM/CanvasHitTest.swift).
// The expected answers are the HTML standard's (the same script prints true in WKWebView).

import XCTest
@testable import Just

nonisolated private final class CanvasHitHost: JustCanvasHost {
    func canvasColor(_ value: String) -> String? { value }
    func canvasDraw(_ canvas: JustHostNode, _ command: JustCanvasCommand) {}
    func canvasPixels(_ canvas: JustHostNode, x: Int, y: Int, width: Int, height: Int) -> [UInt8]? { nil }
    func canvasDataURL(_ canvas: JustHostNode, type: String, quality: Double?) -> String? { nil }
}

final class CanvasHitTestTests: XCTestCase {
    private func check(_ script: String) {
        let page = PageHarness(poison: true)
        let host = CanvasHitHost()
        page.ctx.canvasHost = host
        let r = page.check(script)
        XCTAssertTrue(r.ok, r.detail)
    }

    func testFillRulesEdgesAndTransform() {
        check("""
            const canvas = document.createElement('canvas');
            const x = canvas.getContext('2d');
            const P = CanvasRenderingContext2D.prototype;
            const shape = typeof P.isPointInPath === 'function' && P.isPointInPath.length === 2 && P.isPointInStroke.length === 2;
            x.rect(0, 0, 10, 10); x.rect(2, 2, 6, 6);
            const winding = x.isPointInPath(5, 5) && !x.isPointInPath(5, 5, 'evenodd') && x.isPointInPath(1, 1, 'evenodd')
                && x.isPointInPath(10, 10) && !x.isPointInPath(11, 5) && !x.isPointInPath(NaN, 1) && !x.isPointInPath(5, Infinity);
            let badRule = '';
            try { x.isPointInPath(5, 5, 'odd'); } catch (e) { badRule = e.name; }
            x.beginPath();
            const cleared = !x.isPointInPath(5, 5);
            x.translate(50, 0); x.rect(0, 0, 10, 10); x.resetTransform();
            const moved = x.isPointInPath(55, 5) && !x.isPointInPath(5, 5);
            x.beginPath(); x.arc(100, 100, 20, 0, Math.PI * 2);
            const disc = x.isPointInPath(100, 100) && x.isPointInPath(119, 100) && !x.isPointInPath(115, 115);
            x.beginPath(); x.moveTo(0, 0); x.lineTo(20, 0); x.lineTo(20, 20);   // open: implicitly closed for fill
            const open = x.isPointInPath(15, 5) && !x.isPointInPath(5, 15);
            x.beginPath(); x.roundRect(0, 0, 100, 100, 50);
            const round = !x.isPointInPath(5, 5) && x.isPointInPath(50, 50) && x.isPointInPath(2, 50);
            x.rect(0, 0, 10, 10); canvas.width = canvas.width;
            const reset = !x.isPointInPath(5, 5);
            shape && winding && badRule === 'TypeError' && cleared && moved && disc && open && round && reset
            """)
    }

    func testStrokeWidthAndCaps() {
        check("""
            const x = document.createElement('canvas').getContext('2d');
            x.beginPath(); x.moveTo(0, 50); x.lineTo(100, 50); x.lineWidth = 4;
            const band = x.isPointInStroke(50, 51.5) && !x.isPointInStroke(50, 53) && !x.isPointInStroke(101, 50);
            x.lineCap = 'round';
            const roundCap = x.isPointInStroke(101, 50) && !x.isPointInStroke(103, 50);
            x.lineCap = 'square';
            const squareCap = x.isPointInStroke(101.5, 51.5);
            x.scale(2, 2);
            const scaled = x.isPointInStroke(50, 53) && !x.isPointInStroke(50, 55);   // the width is in the new user space
            band && roundCap && squareCap && scaled && !x.isPointInStroke(NaN, 50)
            """)
    }

    func testPath2D() {
        check("""
            const x = document.createElement('canvas').getContext('2d');
            const square = new Path2D('M0 0 h10 v10 h-10 z');
            const inSquare = x.isPointInPath(square, 5, 5) && !x.isPointInPath(square, 15, 5);
            x.translate(100, 0);
            const moved = x.isPointInPath(square, 105, 5) && !x.isPointInPath(square, 5, 5);
            x.resetTransform();
            const half = new Path2D('M0 0 A10 10 0 0 1 20 0 Z');
            const arcs = x.isPointInPath(half, 10, -5) && !x.isPointInPath(half, 10, 5);
            const built = new Path2D(); built.rect(0, 0, 10, 10); built.rect(2, 2, 6, 6);
            const rule = x.isPointInPath(built, 5, 5) && !x.isPointInPath(built, 5, 5, 'evenodd');
            const outer = new Path2D(); outer.addPath(square, {e: 30});
            const added = x.isPointInPath(outer, 35, 5) && !x.isPointInPath(outer, 5, 5);
            const line = new Path2D('M0 0 L100 0'); x.lineWidth = 2;
            const stroke = x.isPointInStroke(line, 50, 0.9) && !x.isPointInStroke(line, 50, 1.1);
            inSquare && moved && arcs && rule && added && stroke && !x.isPointInPath(new Path2D(), 0, 0)
            """)
    }
}
