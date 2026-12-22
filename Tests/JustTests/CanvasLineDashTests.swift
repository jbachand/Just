import XCTest
@testable import Just

nonisolated private final class CanvasDashHost: JustCanvasHost {
    var patterns: [[Double]] = []
    var offsets: [Double] = []

    func canvasColor(_ value: String) -> String? { value }
    func canvasDraw(_ canvas: JustHostNode, _ command: JustCanvasCommand) {
        if case .lineDash(let pattern) = command { patterns.append(pattern) }
        if case .lineDashOffset(let offset) = command { offsets.append(offset) }
    }
    func canvasPixels(_ canvas: JustHostNode, x: Int, y: Int, width: Int, height: Int) -> [UInt8]? { nil }
    func canvasDataURL(_ canvas: JustHostNode, type: String, quality: Double?) -> String? { nil }
}

final class CanvasLineDashTests: XCTestCase {
    func testDashStateUsesIterableValuesAndFollowsSaveRestoreAndReset() {
        let page = PageHarness(poison: true)
        let host = CanvasDashHost()
        page.ctx.canvasHost = host
        let result = page.check("""
            const canvas = document.createElement('canvas');
            const paint = canvas.getContext('2d');
            const initial = paint.getLineDash().length === 0 && paint.lineDashOffset === 0;
            paint.setLineDash([6,5,2]);
            const copied = paint.getLineDash();
            copied[0] = 50;
            paint.setLineDash([6,-1]);
            paint.setLineDash([Infinity]);
            paint.lineDashOffset = -3;
            paint.lineDashOffset = NaN;
            paint.save();
            paint.setLineDash(new Set([4,1]));
            paint.lineDashOffset = 2;
            const changed = paint.getLineDash().join() === '4,1' && paint.lineDashOffset === 2;
            paint.restore();
            const restored = paint.getLineDash().join() === '6,5,2,6,5,2' && paint.lineDashOffset === -3;
            canvas.width = canvas.width;
            initial && changed && restored && paint.getLineDash().length === 0 && paint.lineDashOffset === 0
            """)
        XCTAssertTrue(result.ok, result.detail)
        XCTAssertEqual(host.patterns, [[6, 5, 2, 6, 5, 2], [4, 1]])
        XCTAssertEqual(host.offsets, [-3, 2])
    }
}
