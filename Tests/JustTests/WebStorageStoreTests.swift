// WebStorageStoreTests.swift
// Just — store parts of JeffJS's WebStorageConformance (HTML §12.2): origins, the area model, quota,
// order, store round trip. The JS-driven cases belong to the Storage interface package (BRG-12b).
//
//   swift build --target JustTests && xcrun xctest -XCTest JustTests.WebStorageStoreTests .build/debug/JustTests.xctest

import XCTest
@testable import Just

final class WebStorageStoreTests: XCTestCase {
    func testOriginKeys() {
        let cases: [(String, String)] = [
            ("https://en.wikipedia.org/wiki/Swift", "https://en.wikipedia.org"),
            ("https://EN.Wikipedia.org:443/x", "https://en.wikipedia.org"),
            ("http://127.0.0.1:8123/a/b.html", "http://127.0.0.1:8123"),
            ("http://localhost:80/", "http://localhost"),
            ("file:///home/x/index.html", "file://"),
            ("blob:https://a.example/123-456", "https://a.example"),
        ]
        for (u, want) in cases { XCTAssertEqual(JustWebStorageOrigin.key(for: URL(string: u)!), want, u) }
    }

    func testAreaPairsRoundTripAndBytes() throws {
        var area = JustWebStorageArea()
        _ = try area.set("k1", "v1", quota: nil)
        _ = try area.set("k2", "\u{4e00}", quota: nil)
        let restored = JustWebStorageArea(pairs: area.pairs)
        XCTAssertEqual(restored, area)
        XCTAssertEqual(restored.bytes, 2 + 2 + 2 + 2)
    }

    func testRestoreDropsItemsPastQuota() {
        let clipped = JustWebStorageArea(pairs: [("a", "1234"), ("b", "123456789"), ("c", "12")], quota: 10)
        XCTAssertEqual(clipped.keys, ["a", "c"])
    }

    func testMissingKeyAndOrder() throws {
        let s = JustMemoryWebStorage(quotaBytes: 4096)
        XCTAssertNil(s.getItem("nope", origin: "o", area: "local_storage"))
        XCTAssertNil(try s.setItem("1", forKey: "b", origin: "o", area: "local_storage"))
        XCTAssertNil(try s.setItem("2", forKey: "a", origin: "o", area: "local_storage"))
        XCTAssertEqual(try s.setItem("3", forKey: "b", origin: "o", area: "local_storage"), "1")
        XCTAssertEqual(s.keys(origin: "o", area: "local_storage"), ["b", "a"])
        XCTAssertEqual(s.key(at: 1, origin: "o", area: "local_storage"), "a")
        XCTAssertNil(s.key(at: 2, origin: "o", area: "local_storage"))
        XCTAssertNil(s.key(at: -1, origin: "o", area: "local_storage"))
        XCTAssertEqual(s.count(origin: "o", area: "local_storage"), 2)
        XCTAssertEqual(s.removeItem("b", origin: "o", area: "local_storage"), "3")
        XCTAssertNil(s.removeItem("b", origin: "o", area: "local_storage"))
        XCTAssertTrue(s.clear(origin: "o", area: "local_storage"))
        XCTAssertFalse(s.clear(origin: "o", area: "local_storage"))
        XCTAssertFalse(s.clear(origin: "never", area: "local_storage"))
    }

    func testQuotaThrowsAndChangesNothing() throws {
        let s = JustMemoryWebStorage(quotaBytes: 4096)
        _ = try s.setItem("old", forKey: "keep", origin: "o", area: "a")
        XCTAssertThrowsError(try s.setItem(String(repeating: "x", count: 5000), forKey: "big", origin: "o", area: "a")) {
            XCTAssertTrue($0 is JustWebStorageError)
        }
        XCTAssertThrowsError(try s.setItem(String(repeating: "y", count: 5000), forKey: "keep", origin: "o", area: "a"))
        XCTAssertNil(s.getItem("big", origin: "o", area: "a"))
        XCTAssertEqual(s.getItem("keep", origin: "o", area: "a"), "old")
        XCTAssertEqual(s.count(origin: "o", area: "a"), 1)
        // Shrinking an item past quota never throws; areas have separate quotas.
        XCTAssertNoThrow(try s.setItem(String(repeating: "z", count: 4000), forKey: "other", origin: "o", area: "b"))
    }

    func testLatin1VersusWideCost() throws {
        let s = JustMemoryWebStorage(quotaBytes: 4096)
        XCTAssertNoThrow(try s.setItem(String(repeating: "\u{e9}", count: 4000), forKey: "k", origin: "o", area: "a"))
        _ = s.clear(origin: "o", area: "a")
        XCTAssertThrowsError(try s.setItem(String(repeating: "\u{4e00}", count: 2100), forKey: "k", origin: "o", area: "a"))
    }

    func testOriginsIsolatedAndRemoveAll() throws {
        let s = JustMemoryWebStorage()
        XCTAssertEqual(s.quotaBytes, JustMemoryWebStorage.defaultQuotaBytes)
        _ = try s.setItem("1", forKey: "k", origin: "https://a.example", area: "local_storage")
        XCTAssertNil(s.getItem("k", origin: "https://b.example", area: "local_storage"))
        XCTAssertEqual(s.bytes(origin: "https://a.example"), 2)
        s.removeAll()
        XCTAssertNil(s.getItem("k", origin: "https://a.example", area: "local_storage"))
    }
}
