import XCTest
@testable import Just

nonisolated private final class CanvasImageDataHost: JustCanvasHost {
    var writes: [(pixels: [UInt8], coordinates: [Int])] = []

    func canvasColor(_ value: String) -> String? { value }
    func canvasDraw(_ canvas: JustHostNode, _ command: JustCanvasCommand) {
        if case .putImageData(let pixels, let width, let height, let x, let y,
                              let dirtyX, let dirtyY, let dirtyWidth, let dirtyHeight) = command {
            writes.append((pixels, [width, height, x, y, dirtyX, dirtyY, dirtyWidth, dirtyHeight]))
        }
    }
    func canvasPixels(_ canvas: JustHostNode, x: Int, y: Int, width: Int, height: Int) -> [UInt8]? { nil }
    func canvasDataURL(_ canvas: JustHostNode, type: String, quality: Double?) -> String? { nil }
}

final class CanvasImageDataTests: XCTestCase {
    private func makePage() -> (PageHarness, CanvasImageDataHost) {
        let page = PageHarness(poison: ProcessInfo.processInfo.environment["JUST_POISON"] == "1")
        let host = CanvasImageDataHost()
        page.ctx.canvasHost = host
        return (page, host)
    }

    func testCreatesIndependentTransparentRGBA8StorageAndChecksDimensionsAndSettings() {
        let (page, host) = makePage()
        let result = page.check("""
            const ctx = document.createElement('canvas').getContext('2d');
            const original = ctx.createImageData(-3.9, 2, {colorSpace:'srgb', pixelFormat:'rgba-unorm8'});
            const initial = original.data.every(channel => channel === 0);
            original.data[0] = 213;
            const clone = ctx.createImageData(original);
            function errorFrom(action) { try { action(); return 'none'; } catch (error) { return error.name; } }
            const errors = [
                errorFrom(() => ctx.createImageData(0, 1)),
                errorFrom(() => ctx.createImageData(1, -0)),
                errorFrom(() => ctx.createImageData(Infinity, 1)),
                errorFrom(() => ctx.createImageData(2147483648, 1)),
                errorFrom(() => ctx.createImageData(-2147483648, 1)),
                errorFrom(() => ctx.createImageData(1, 1, {colorSpace:'display-p3'})),
                errorFrom(() => ctx.createImageData(1, 1, {pixelFormat:'rgba-float16'})),
                errorFrom(() => ctx.createImageData(1, 1, {pixelFormat:'unknown'})),
                errorFrom(() => ctx.createImageData({width:3,height:2}))
            ];
            initial && original instanceof ImageData && original.width === 3 && original.height === 2 &&
                original.colorSpace === 'srgb' && original.pixelFormat === 'rgba-unorm8' &&
                original.data instanceof Uint8ClampedArray && original.data === original.data && original.data.length === 24 &&
                clone instanceof ImageData && clone.width === 3 && clone.height === 2 && clone.data !== original.data &&
                clone.data.buffer !== original.data.buffer && clone.data.every(channel => channel === 0) &&
                errors.join(',') === 'IndexSizeError,IndexSizeError,TypeError,TypeError,RangeError,NotSupportedError,NotSupportedError,TypeError,TypeError'
            """)
        XCTAssertTrue(result.ok, result.detail)
        XCTAssertTrue(host.writes.isEmpty)
    }

    func testCopiesExactBytesAndSendsFullAndDirtySourceCoordinates() {
        let (page, host) = makePage()
        let result = page.check("""
            const ctx = document.createElement('canvas').getContext('2d');
            const image = ctx.createImageData(2, 1);
            image.data.set([10, 20, 30, 255, 40, 50, 60, 128]);
            const full = ctx.putImageData(image, -2.9, 3);
            image.data[0] = 81;
            const dirty = ctx.putImageData(image, 4, -5, 2, -1, -2, 3);
            image.data[0] = 99;
            ctx.putImageData(image, 0, 0, 0, 0, 0, 1);
            full === undefined && dirty === undefined
            """)
        XCTAssertTrue(result.ok, result.detail)
        XCTAssertEqual(host.writes.map(\.coordinates), [[2, 1, -2, 3, 0, 0, 2, 1], [2, 1, 4, -5, 2, -1, -2, 3]])
        XCTAssertEqual(host.writes.map(\.pixels), [[10, 20, 30, 255, 40, 50, 60, 128], [81, 20, 30, 255, 40, 50, 60, 128]])
    }

    func testRejectsDetachedSourceBeforeEmptyRectangleAndAllowsFreshClone() {
        let (page, host) = makePage()
        let result = page.check("""
            const ctx = document.createElement('canvas').getContext('2d');
            const image = ctx.createImageData(1, 2);
            function errorFrom(action) { try { action(); return 'none'; } catch (error) { return error.name; } }
            const errors = [
                errorFrom(() => ctx.putImageData(Object.create(ImageData.prototype), 0, 0)),
                errorFrom(() => ctx.putImageData(image, 2147483648, 0)),
                errorFrom(() => ctx.putImageData(image, 0, 0, 1, 1)),
                errorFrom(() => ctx.putImageData(image, 0, 0, 0, 0, 1, NaN))
            ];
            image.data.buffer.transfer();
            errors.push(errorFrom(() => ctx.putImageData(image, 0, 0)));
            errors.push(errorFrom(() => ctx.putImageData(image, 0, 0, 0, 0, 0, 2)));
            const fresh = ctx.createImageData(image);
            image.data.byteLength === 0 && fresh.width === 1 && fresh.height === 2 && fresh.data.length === 8 &&
                fresh.data.every(channel => channel === 0) &&
                errors.join(',') === 'TypeError,TypeError,TypeError,TypeError,InvalidStateError,InvalidStateError'
            """)
        XCTAssertTrue(result.ok, result.detail)
        XCTAssertTrue(host.writes.isEmpty)
    }

    func testImageDataConstructorBothOverloads() {
        let (page, host) = makePage()
        let result = page.check("""
            function errorFrom(action) { try { action(); return 'none'; } catch (error) { return error.name; } }
            const a = new ImageData(3, 2);
            const bytes = new Uint8ClampedArray(16); bytes[5] = 7;
            const b = new ImageData(bytes, 2);
            const c = new ImageData(bytes, 1, 4, {colorSpace:'srgb'});
            const errors = [
                errorFrom(() => new ImageData(0, 1)),
                errorFrom(() => new ImageData(1)),
                errorFrom(() => ImageData(1, 1)),
                errorFrom(() => new ImageData(0x80000000, 1)),
                errorFrom(() => new ImageData(new Uint8ClampedArray(6), 1)),
                errorFrom(() => new ImageData(new Uint8ClampedArray(12), 2)),
                errorFrom(() => new ImageData(bytes, 2, 3)),
                errorFrom(() => new ImageData(1, 1, {colorSpace:'display-p3'}))
            ];
            const ctx = document.createElement('canvas').getContext('2d');
            ctx.putImageData(b, 0, 0);
            ImageData.length === 2 && a instanceof ImageData && a.width === 3 && a.height === 2 && a.data.length === 24 &&
                a.data.every(x => x === 0) && b.width === 2 && b.height === 2 && b.data === bytes && b.data[5] === 7 &&
                c.width === 1 && c.height === 4 && Object.getPrototypeOf(b) === ImageData.prototype &&
                errors.join(',') === 'IndexSizeError,TypeError,TypeError,RangeError,InvalidStateError,IndexSizeError,IndexSizeError,NotSupportedError'
            """)
        XCTAssertTrue(result.ok, result.detail)
        XCTAssertEqual(host.writes.count, 1)
        XCTAssertEqual(host.writes.first?.pixels[5], 7)
    }
}
