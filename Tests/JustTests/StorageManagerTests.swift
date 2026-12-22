import Foundation
import XCTest
@testable import Just

final class StorageManagerTests: XCTestCase {
    func testNativePromisesAndScopedEstimate() throws {
        let page = PageHarness(poison: true)
        let store = JustMemoryWebStorage(quotaBytes: 4096)
        let host = JustWebStorageHost(store: store)
        let local = try XCTUnwrap(URL(string: "http://localhost:9191/a"))
        let other = try XCTUnwrap(URL(string: "http://localhost:9192/a"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databases = JustFileIndexedDB(directory: directory)
        func estimate(_ origin: String) throws -> JustStorageEstimate {
            let local = UInt64(clamping: store.bytes(origin: origin, area: "local_storage"))
            return JustStorageEstimate(usage: local + (try databases.bytes(origin: origin)))
        }
        page.ctx.configureWebStorage(url: local, host: host)
        page.ctx.installStorageManager(for: local, estimate: estimate(_:))
        let alternate = page.ctx.newRealm()
        alternate.configureWebStorage(url: other, host: host)
        alternate.installStorageManager(for: other, estimate: estimate(_:))
        let interface = page.check("""
            const manager = navigator.storage;
            const descriptor = Object.getOwnPropertyDescriptor(Navigator.prototype, 'storage');
            let illegal = false;
            try { new StorageManager(); } catch (e) { illegal = e instanceof TypeError; }
            illegal && descriptor.enumerable && descriptor.configurable && typeof descriptor.get === 'function' &&
                descriptor.set === undefined && manager === navigator.storage && manager instanceof StorageManager &&
                Object.prototype.toString.call(manager) === '[object StorageManager]'
            """)
        XCTAssertTrue(interface.ok, interface.detail)
        page.run("""
            var results;
            const estimatePromise = navigator.storage.estimate();
            Promise.all([estimatePromise, navigator.storage.persist(), navigator.storage.persisted(),
                StorageManager.prototype.estimate.call({}).catch(e => e.name),
                navigator.storage.getDirectory().catch(e => e.name)]).then(r => results = r);
            var initiallyPending = estimatePromise instanceof Promise && results === undefined;
            """)
        XCTAssertTrue(page.check("initiallyPending").ok)
        page.settle()
        XCTAssertTrue(page.check("results[0].usage === 0 && !('quota' in results[0]) && results.slice(1).join('|') === 'false|false|TypeError|NotSupportedError'").ok)
        page.run("localStorage.setItem('token', 'owned'); sessionStorage.setItem('session', 'ignored');")
        page.run("navigator.storage.estimate().then(result => globalThis.usage = result.usage);")
        page.settle()
        XCTAssertTrue(page.check("usage === 10").ok)
        let localKey = JustWebStorageOrigin.key(for: local)
        let revision = try databases.commit(origin: localKey, name: "owner", expectedRevision: nil, changes: [.setVersion(1)])
        let diskBytes = try databases.bytes(origin: localKey)
        XCTAssertGreaterThan(diskBytes, 0)
        page.run("navigator.storage.estimate().then(result => globalThis.usage = result.usage);")
        page.settle()
        XCTAssertTrue(page.check("usage === \(10 + diskBytes)").ok)
        _ = page.check("navigator.storage.estimate().then(result => globalThis.usage = result.usage)", in: alternate)
        page.settle()
        XCTAssertTrue(page.check("usage === 0", in: alternate).ok)
        try databases.delete(origin: localKey, name: "owner", expectedRevision: revision)
        XCTAssertEqual(try databases.bytes(origin: localKey), 0)
    }

    func testSecureExposureAndProviderFailure() throws {
        let page = PageHarness(poison: true)
        func unavailable(_ ctx: JustContext) {
            XCTAssertTrue(page.check("typeof StorageManager === 'undefined' && !('storage' in navigator)", in: ctx).ok)
        }
        unavailable(page.ctx)
        for address in ["http://example.test/page", "data:text/html,opaque", "file:///probe.html"] {
            let ctx = page.ctx.newRealm()
            ctx.installStorageManager(for: try XCTUnwrap(URL(string: address))) { _ in
                XCTFail("An unsupported origin called the provider")
                return JustStorageEstimate(usage: 0)
            }
            unavailable(ctx)
        }
        enum BackendError: Error { case unavailable }
        page.ctx.installStorageManager(for: try XCTUnwrap(URL(string: "https://example.test/"))) { _ in
            throw BackendError.unavailable
        }
        page.run("navigator.storage.estimate().catch(e => globalThis.rejected = e instanceof TypeError);")
        page.settle()
        XCTAssertTrue(page.check("rejected === true").ok)
        let alternate = page.ctx.newRealm()
        alternate.installStorageManager(for: try XCTUnwrap(URL(string: "https://other.example/"))) { _ in
            JustStorageEstimate(usage: 10, quota: 4096)
        }
        _ = page.check("navigator.storage.estimate().then(result => globalThis.estimate = result)", in: alternate)
        page.settle()
        XCTAssertTrue(page.check("estimate.usage === 10 && estimate.quota === 4096", in: alternate).ok)
    }
}
