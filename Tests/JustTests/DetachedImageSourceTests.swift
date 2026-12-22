import XCTest
@testable import Just

final class DetachedImageSourceTests: XCTestCase {
    private func connect(_ page: PageHarness, sourceChanged: @escaping (JustHostNode) -> Void) {
        page.ctx.imageHost = JustImageHost(
            info: { _ in JustImageInfo(currentSrc: "", naturalWidth: 0, naturalHeight: 0, complete: false) },
            decode: { _, complete in complete(false) },
            updateDetachedSource: sourceChanged
        )
    }

    func testDetachedSrcUsesLatestSourceWithoutExplicitDecode() {
        let page = PageHarness()
        var updates: [String?] = []
        connect(page) { image in updates.append(justDOMAttrByNS(image, nil, "src")?.value) }
        page.run("""
            var image = new Image();
            image.src = 'discard.png';
            image.src = 'hero.png';
            image.setAttribute('width', '30');
            """)
        XCTAssertTrue(updates.isEmpty)
        page.rt.drainMicrotasks()
        XCTAssertEqual(updates, ["hero.png"])
        page.run("image.removeAttribute('src');")
        page.rt.drainMicrotasks()
        XCTAssertEqual(updates, ["hero.png", nil])
    }

    func testConnectedAndLazyImagesKeepTheirExistingLoader() {
        let page = PageHarness()
        var updates: [String?] = []
        connect(page) { image in updates.append(justDOMAttrByNS(image, nil, "src")?.value) }
        page.run("""
            var before = new Image(), after = new Image(), insideShadow = new Image();
            before.src = 'before.png';
            document.body.appendChild(before);
            document.body.appendChild(after);
            after.src = 'after.png';
            var container = document.createElement('div');
            document.body.appendChild(container);
            container.attachShadow({mode: 'open'}).appendChild(insideShadow);
            insideShadow.src = 'shadow.png';
            var lazy = new Image();
            lazy.src = 'lazy.png';
            lazy.loading = 'lazy';
            """)
        page.rt.drainMicrotasks()
        XCTAssertTrue(updates.isEmpty, "Unexpected detached loads: \(updates)")
    }

    func testPendingDetachedSourceOwnsNodeAndIsReleasedAtTeardown() {
        let page = PageHarness()
        var updates = 0
        var pending: JustHostNode?
        connect(page) { node in updates += 1; pending = node }
        page.run("(() => { let dropped = new Image(); dropped.src = 'first.png'; })();")
        page.rt.drainMicrotasks()
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(pending.flatMap { justDOMAttrByNS($0, nil, "src")?.value }, "first.png")
        pending = nil
        page.run("var closing = new Image(); closing.src = 'closing.png';")
        page.rt.teardown()
        XCTAssertEqual(updates, 1)
    }
}
