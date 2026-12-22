import XCTest
@testable import Just

final class ImageDecodeTests: XCTestCase {
    private func makePage() -> PageHarness {
        PageHarness(poison: ProcessInfo.processInfo.environment["JUST_POISON"] == "1")
    }

    func testDecodeUsesTheSourceAtTheMicrotaskAndResolvesInATask() {
        let page = makePage()
        var requests: [(String, (Bool) -> Void)] = []
        page.ctx.imageHost = JustImageHost(info: { _ in
            JustImageInfo(currentSrc: "https://test.local/hero.png", naturalWidth: 40, naturalHeight: 20, complete: true)
        }, decode: { image, complete in
            requests.append((image.justAttributes.first { $0.name == "src" }?.value ?? "", complete))
        })
        page.run("""
            var hero = new Image();
            var result = '';
            var pending = hero.decode();
            hero.src = 'hero.png';
            pending.then(value => { result = String(value); });
            """)
        XCTAssertTrue(requests.isEmpty)
        page.rt.drainMicrotasks()
        XCTAssertEqual(requests.map(\.0), ["hero.png"])
        requests.first?.1(true)
        XCTAssertTrue(page.check("result === ''").ok)
        XCTAssertTrue(page.rt.tick())
        let result = page.check("""
            pending instanceof Promise && result === 'undefined' && hero.currentSrc === 'https://test.local/hero.png' &&
                hero.complete && hero.naturalWidth === 40 && hero.naturalHeight === 20
            """)
        XCTAssertTrue(result.ok, result.detail)
    }

    func testSourceReplacementRejectsEvenWhenTheOldDecodeHasNotCompleted() {
        let page = makePage()
        var requests: [(Bool) -> Void] = []
        page.ctx.imageHost = JustImageHost(info: { _ in
            JustImageInfo(currentSrc: "", naturalWidth: 0, naturalHeight: 0, complete: false)
        }, decode: { _, complete in requests.append(complete) })
        page.run("""
            var hero = new Image();
            hero.src = 'old.png';
            var oldResult = 'pending', newResult = 'pending';
            hero.decode().then(() => { oldResult = 'resolved'; }, error => { oldResult = error.name; });
            """)
        page.rt.drainMicrotasks()
        page.run("""
            hero.setAttribute('src', 'replacement.png');
            hero.setAttribute('src', 'old.png');
            hero.decode().then(() => { newResult = 'resolved'; }, error => { newResult = error.name; });
            """)
        page.rt.drainMicrotasks()
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(page.rt.tick())
        XCTAssertTrue(page.check("oldResult === 'EncodingError' && newResult === 'pending'").ok)
        requests.first?(true)
        requests.last?(true)
        XCTAssertTrue(page.rt.tick())
        XCTAssertTrue(page.check("oldResult === 'EncodingError' && newResult === 'resolved'").ok)
    }

    func testDecoderFailureAndWrongReceiverAndLaterRetirement() {
        let page = makePage()
        var requests: [(Bool) -> Void] = []
        page.ctx.imageHost = JustImageHost(info: { _ in
            JustImageInfo(currentSrc: "", naturalWidth: 0, naturalHeight: 0, complete: false)
        }, decode: { _, complete in requests.append(complete) })
        page.run("""
            var broken = new Image();
            broken.src = 'bad.png';
            var outcomes = [];
            HTMLImageElement.prototype.decode.call(document.body).catch(error => { outcomes.push(error.name); });
            broken.decode().catch(error => { outcomes.push(error.name); });
            """)
        page.rt.drainMicrotasks()
        requests.first?(false)
        XCTAssertTrue(page.rt.tick())
        XCTAssertTrue(page.check("outcomes.join() === 'TypeError,EncodingError'").ok)
        page.run("broken.decode();")
        page.rt.drainMicrotasks()
        XCTAssertEqual(requests.count, 2)
        page.rt.teardown()
        requests.last?(true)
    }
}
